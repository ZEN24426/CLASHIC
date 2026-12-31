package mortis_ctl.hub

import mortis_ctl.hub.route

import std.convert.*
import std.fs
import std.sync.AtomicBool
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.context
import mutsumi_base.common.net
import mutsumi_inbound.adapter.inbound
import mutsumi_contract.constant
import mutsumi_core.component.geodata

func assertNotOnlineProxyPort(port: Int64): Unit {
    @Assert(port > 0, true)
    @Assert(port != 7890, true)
    @Assert(port != 7891, true)
    @Assert(port != 9090, true)
    @Assert(port != 19097, true)
}

func extractPortFromAddr(addr: String): Int64 {
    match (addr.lastIndexOf(":")) {
        case Some(idx) =>
            match (Int64.tryParse(addr[(idx + 1)..addr.size])) {
                case Some(p) => return p
                case None => return -1
            }
        case None => return -1
    }
}

func newGeoMockRequest(body: String): route.Request {
    let req = route.Request()
    req.Method = "POST"
    req.Path = "/configs/geo"
    req.Body = body.toArray()
    return req
}

func newGeoTestResponseWriter(): route.ResponseWriter {
    let (serverConn, _) = net.Pipe()
    return route.ResponseWriter(serverConn)
}

func makeTempGeoHome(tag: String): String {
    let ts = DateTime.now().toUnixTimeStamp().toNanoseconds()
    let dir = "/tmp/clashic-geo-test-${tag}-${ts}"
    fs.Directory.create(dir, recursive: true)
    return dir
}

func cleanupTempGeoHome(dir: String): Unit {
    try {
        if (fs.exists(dir)) {
            fs.remove(dir, recursive: true)
        }
    } catch (_: Exception) {
        ()
    }
}

class GeoMockHttpServer {
    public let listener: net.Listener
    public let port: Int64
    private let stopFlag: AtomicBool = AtomicBool(false)

    init(statusCode: Int64, statusText: String, payload: Array<Byte>) {
        let lc = inbound.NewListenConfig()
        let l = lc.Listen(context.Background(), "tcp", "127.0.0.1:0")
        let p = extractPortFromAddr(l.Addr().toString())
        assertNotOnlineProxyPort(p)
        this.listener = l
        this.port = p

        spawn {
            while (!this.stopFlag.load()) {
                let conn = try {
                    this.listener.Accept()
                } catch (_: Exception) {
                    break
                }
                try {
                    // Drain request headers
                    let buf = Array<Byte>(4096, repeat: 0)
                    let _ = conn.Read(buf, 0, buf.size)
                    let header = "HTTP/1.1 ${statusCode} ${statusText}\r\nContent-Length: ${payload.size}\r\nConnection: close\r\n\r\n"
                    let hb = header.toArray()
                    let _ = conn.Write(hb, 0, hb.size)
                    if (payload.size > 0) {
                        let _ = conn.Write(payload, 0, payload.size)
                    }
                } catch (_: Exception) {
                    ()
                } finally {
                    try { conn.Close() } catch (_: Exception) { () }
                }
            }
        }
    }

    public func url(path: String): String {
        return "http://127.0.0.1:${port}${path}"
    }

    public func close(): Unit {
        stopFlag.store(true)
        try {
            listener.Close()
        } catch (_: Exception) {
            ()
        }
    }
}

@Test
class ConfigsGeoTests {
    @TestCase
    func testGeoUpdateSuccessAtomicWriteNoTmp() {
        let prevHome = constant.Path.HomeDir()
        let prevMmdb = geodata.MmdbUrl()
        let prevGeoIp = geodata.GeoIpUrl()
        let prevGeoSite = geodata.GeoSiteUrl()
        let prevAsn = geodata.ASNUrl()
        let tmpHome = makeTempGeoHome("ok")
        let newBytes = "MOCK_GEO_DATA_V2_ATOMIC".toArray()
        let srv = GeoMockHttpServer(200, "OK", newBytes)
        try {
            constant.Path.SetHomeDir(tmpHome)
            geodata.SetMmdbUrl(srv.url("/Country.mmdb"))
            geodata.SetGeoIpUrl("")
            geodata.SetGeoSiteUrl(srv.url("/GeoSite.dat"))
            geodata.SetASNUrl("")

            let req = newGeoMockRequest("")
            let w = newGeoTestResponseWriter()
            route.HandleGeoUpdate(w, req)
            @Expect(w.Status(), 204)

            let mmdbPath = constant.Path.MMDB()
            let sitePath = constant.Path.GeoSite()
            @Expect(fs.exists(mmdbPath), true)
            @Expect(fs.exists(sitePath), true)
            @Expect(String.fromUtf8(fs.File.readFrom(mmdbPath)), "MOCK_GEO_DATA_V2_ATOMIC")
            @Expect(String.fromUtf8(fs.File.readFrom(sitePath)), "MOCK_GEO_DATA_V2_ATOMIC")
            @Expect(fs.exists("${mmdbPath}.tmp"), false)
            @Expect(fs.exists("${sitePath}.tmp"), false)
        } finally {
            srv.close()
            constant.Path.SetHomeDir(prevHome)
            geodata.SetMmdbUrl(prevMmdb)
            geodata.SetGeoIpUrl(prevGeoIp)
            geodata.SetGeoSiteUrl(prevGeoSite)
            geodata.SetASNUrl(prevAsn)
            cleanupTempGeoHome(tmpHome)
        }
    }

    @TestCase
    func testGeoUpdateFailurePreservesOldFileOn500AndEmptyBody() {
        let prevHome = constant.Path.HomeDir()
        let prevMmdb = geodata.MmdbUrl()
        let prevGeoIp = geodata.GeoIpUrl()
        let prevGeoSite = geodata.GeoSiteUrl()
        let prevAsn = geodata.ASNUrl()
        let tmpHome = makeTempGeoHome("fail")
        let oldContent = "ORIGINAL_GOOD_MMDB_BYTES"
        let srv500 = GeoMockHttpServer(500, "Internal Server Error", "boom".toArray())
        let srvEmpty = GeoMockHttpServer(200, "OK", Array<Byte>(0, repeat: 0))
        try {
            constant.Path.SetHomeDir(tmpHome)
            let mmdbPath = constant.Path.MMDB()
            fs.File.writeTo(mmdbPath, oldContent.toArray())
            geodata.SetGeoIpUrl("")
            geodata.SetGeoSiteUrl("")
            geodata.SetASNUrl("")

            // Case 1: mock returns HTTP 500
            geodata.SetMmdbUrl(srv500.url("/Country.mmdb"))
            let w1 = newGeoTestResponseWriter()
            route.HandleGeoUpdate(w1, newGeoMockRequest(""))
            @Expect(w1.Status(), 500)
            @Expect(String.fromUtf8(fs.File.readFrom(mmdbPath)), oldContent)
            @Expect(fs.exists("${mmdbPath}.tmp"), false)

            // Case 2: mock returns HTTP 200 with empty body
            geodata.SetMmdbUrl(srvEmpty.url("/Country.mmdb"))
            let w2 = newGeoTestResponseWriter()
            route.HandleGeoUpdate(w2, newGeoMockRequest(""))
            @Expect(w2.Status(), 500)
            @Expect(String.fromUtf8(fs.File.readFrom(mmdbPath)), oldContent)
            @Expect(fs.exists("${mmdbPath}.tmp"), false)
        } finally {
            srv500.close()
            srvEmpty.close()
            constant.Path.SetHomeDir(prevHome)
            geodata.SetMmdbUrl(prevMmdb)
            geodata.SetGeoIpUrl(prevGeoIp)
            geodata.SetGeoSiteUrl(prevGeoSite)
            geodata.SetASNUrl(prevAsn)
            cleanupTempGeoHome(tmpHome)
        }
    }

    @TestCase
    func testGeoUpdateRejectsIllegalSchemesAndEmptyConfig() {
        let prevHome = constant.Path.HomeDir()
        let prevMmdb = geodata.MmdbUrl()
        let prevGeoIp = geodata.GeoIpUrl()
        let prevGeoSite = geodata.GeoSiteUrl()
        let prevAsn = geodata.ASNUrl()
        let tmpHome = makeTempGeoHome("scheme")
        try {
            constant.Path.SetHomeDir(tmpHome)
            geodata.SetMmdbUrl("")
            geodata.SetGeoIpUrl("")
            geodata.SetGeoSiteUrl("")
            geodata.SetASNUrl("")

            // Empty config -> 400
            let wEmpty = newGeoTestResponseWriter()
            route.HandleGeoUpdate(wEmpty, newGeoMockRequest(""))
            @Expect(wEmpty.Status(), 400)

            // Override with file:// scheme -> 400, zero files written
            let wFile = newGeoTestResponseWriter()
            route.HandleGeoUpdate(wFile, newGeoMockRequest("{\"mmdb\":\"file:///etc/passwd\"}"))
            @Expect(wFile.Status(), 400)
            @Expect(fs.exists(constant.Path.MMDB()), false)

            // Configured ftp:// scheme -> 400, zero files written
            geodata.SetMmdbUrl("ftp://127.0.0.1/Country.mmdb")
            let wFtp = newGeoTestResponseWriter()
            route.HandleGeoUpdate(wFtp, newGeoMockRequest(""))
            @Expect(wFtp.Status(), 400)
            @Expect(fs.exists(constant.Path.MMDB()), false)

            // Path traversal guard check
            @Expect(route.IsSafeGeoTargetPath("${tmpHome}/../escape.mmdb"), false)
            @Expect(route.IsSafeGeoTargetPath("/etc/passwd"), false)
            @Expect(route.IsSafeGeoTargetPath("${tmpHome}/geoip.metadb"), true)
        } finally {
            constant.Path.SetHomeDir(prevHome)
            geodata.SetMmdbUrl(prevMmdb)
            geodata.SetGeoIpUrl(prevGeoIp)
            geodata.SetGeoSiteUrl(prevGeoSite)
            geodata.SetASNUrl(prevAsn)
            cleanupTempGeoHome(tmpHome)
        }
    }
}
