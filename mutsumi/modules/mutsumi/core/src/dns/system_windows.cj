package mutsumi_core.dns

@When[os == "Windows"]
import mutsumi_base.win_net

@When[os == "Windows"]
func dnsReadConfig(): (Array<String>, Option<Exception>) {
    let servers = win_net.queryWindowsDnsServers()
    if (servers.size == 0) {
        return (["114.114.114.114", "8.8.8.8"], None)
    }
    return (servers, None)
}
