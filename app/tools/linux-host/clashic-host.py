#!/usr/bin/env python3
"""CLASHIC Linux 宿主（宿主侧驱动程序）。

用法：
  ./clashic-host.py run    --config <clash.yaml> [--core <clashic-core>] [--home <目录>]
  ./clashic-host.py smoke  [--core <clashic-core>]

协议（见项目 docs/nova/socket-doc.md）：
  * 宿主监听 Unix socket，clashic-core 进程反向连接（内核是客户端）。
  * 帧 = 4 字节小端长度 + JSON。
  * 方法调用 {"id","method","arguments"} / 响应 {"id","result","error"}
    / 事件 {"method","arguments"}（事件无 id）。
  * 典型顺序：initClash → setupConfig（从 <home-dir>/config.yaml 加载）
    → startListener → … → shutdown。
  * 关闭时务必先 conn.shutdown(SHUT_RDWR) 再 close()：阻塞中的 recv
    持有文件引用，仅 close() 不会向对端发出 FIN，内核进程将无法退出。
"""
import argparse
import json
import os
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time

DEFAULT_CORE = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "build-linux", "clashic-core"
)


def recv_frame(conn):
    hdr = b""
    while len(hdr) < 4:
        chunk = conn.recv(4 - len(hdr))
        if not chunk:
            raise EOFError("connection closed")
        hdr += chunk
    (length,) = struct.unpack("<I", hdr)
    data = b""
    while len(data) < length:
        chunk = conn.recv(length - len(data))
        if not chunk:
            raise EOFError("connection closed mid-frame")
        data += chunk
    return data


def send_frame(conn, obj):
    data = json.dumps(obj).encode()
    conn.sendall(struct.pack("<I", len(data)) + data)


class CoreSession:
    """一个与 clashic-core 进程的会话。"""

    def __init__(self, core_path, socket_dir=None):
        self.core_path = os.path.abspath(core_path)
        self.socket_dir = socket_dir or tempfile.mkdtemp(prefix="clashic-host-")
        self.sock_path = os.path.join(self.socket_dir, "clashic.sock")
        self.proc = None
        self.conn = None
        self._responses = {}
        self._events = []
        self._lock = threading.Lock()
        self._call_no = 0
        self._reader = None
        self._listener = None

    # -- 生命周期 ---------------------------------------------------------
    def start(self, wait=15):
        self._listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        if os.path.exists(self.sock_path):
            os.unlink(self.sock_path)
        self._listener.bind(self.sock_path)
        self._listener.listen(1)
        self._listener.settimeout(wait)
        self.proc = subprocess.Popen([self.core_path, self.sock_path])
        self.conn, _ = self._listener.accept()
        self.conn.settimeout(None)
        self._reader = threading.Thread(target=self._read_loop, daemon=True)
        self._reader.start()
        return self

    def _read_loop(self):
        try:
            while True:
                frame = recv_frame(self.conn)
                msg = json.loads(frame)
                if msg.get("id"):
                    with self._lock:
                        self._responses[msg["id"]] = msg
                else:
                    with self._lock:
                        self._events.append(msg)
        except (EOFError, OSError):
            pass

    # -- 方法调用 ---------------------------------------------------------
    def call(self, method, arguments=None, wait=30):
        with self._lock:
            self._call_no += 1
            cid = f"c{self._call_no}"
        payload = {"id": cid, "method": method}
        if arguments is not None:
            payload["arguments"] = arguments
        send_frame(self.conn, payload)
        deadline = time.time() + wait
        while True:
            with self._lock:
                resp = self._responses.pop(cid, None)
            if resp is not None:
                if resp.get("error"):
                    raise RuntimeError(f"{method} 失败: {resp['error']}")
                return resp.get("result")
            if time.time() > deadline:
                raise TimeoutError(f"等待 {method} 响应超时")
            time.sleep(0.02)

    @property
    def events(self):
        with self._lock:
            return list(self._events)

    # -- 关闭 -------------------------------------------------------------
    def shutdown_core(self):
        """调用 shutdown 方法并等内核进程退出（正常退出路径）。"""
        try:
            self.call("shutdown")
        except Exception:
            pass
        self._close_socket()
        if self.proc:
            try:
                self.proc.wait(timeout=8)
            except subprocess.TimeoutExpired:
                self.proc.kill()
        return self.proc.returncode if self.proc else 0

    def _close_socket(self):
        if self.conn:
            try:
                self.conn.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            self.conn.close()
            self.conn = None
        if self._listener:
            self._listener.close()
            self._listener = None
        if os.path.exists(self.sock_path):
            os.unlink(self.sock_path)

    def terminate(self):
        """异常路径：直接向内核进程发 SIGTERM（内核有信号清理逻辑）。"""
        self._close_socket()
        if self.proc and self.proc.poll() is None:
            self.proc.send_signal(signal.SIGTERM)
            try:
                self.proc.wait(timeout=8)
            except subprocess.TimeoutExpired:
                self.proc.kill()

    def cleanup(self):
        shutil.rmtree(self.socket_dir, ignore_errors=True)


# -- run 模式 --------------------------------------------------------------


def _socks5_http_check(host, port, target, target_port, timeout=10):
    """经 SOCKS5 代理对 target:80 发起 HTTP GET，返回状态码。纯标准库。"""
    with socket.create_connection((host, port), timeout=timeout) as s:
        s.settimeout(timeout)
        s.sendall(b"\x05\x01\x00")  # 无认证
        if s.recv(2) != b"\x05\x00":
            raise RuntimeError("SOCKS5 握手被拒绝")
        req = (
            b"\x05\x01\x00\x03"
            + bytes([len(target)]) + target.encode()
            + struct.pack(">H", target_port)
        )
        s.sendall(req)
        resp = s.recv(10)
        if len(resp) < 2 or resp[1] != 0:
            raise RuntimeError(f"SOCKS5 CONNECT 失败: {resp!r}")
        s.sendall(
            f"GET /generate_204 HTTP/1.1\r\nHost: {target}\r\n"
            "User-Agent: clashic-host-smoke\r\nConnection: close\r\n\r\n".encode()
        )
        data = b""
        while b"\r\n\r\n" not in data:
            chunk = s.recv(4096)
            if not chunk:
                break
            data += chunk
        head = data.split(b"\r\n", 1)[0].decode(errors="replace")
        return int(head.split()[1])


def cmd_run(args):
    home = os.path.abspath(args.home)
    os.makedirs(home, exist_ok=True)
    target_cfg = os.path.join(home, "config.yaml")
    shutil.copyfile(os.path.abspath(args.config), target_cfg)

    session = CoreSession(args.core)
    session.start()
    print(f"[host] 内核已连接 (pid={session.proc.pid})")
    try:
        session.call("initClash", {"home-dir": home, "version": 1})
        session.call(
            "setupConfig",
            {"selected-map": {}, "test-url": args.test_url},
        )
        session.call("startListener")
        print(f"[host] 代理已启动，配置: {target_cfg}")
        print("[host] 日志与事件将持续输出，Ctrl+C 停止")

        stop = threading.Event()

        def on_signal(signum, frame):
            stop.set()

        signal.signal(signal.SIGINT, on_signal)
        signal.signal(signal.SIGTERM, on_signal)
        last_event = 0
        while not stop.is_set():
            events = session.events
            for ev in events[last_event:]:
                print("[event]", json.dumps(ev, ensure_ascii=False)[:200])
            last_event = len(events)
            time.sleep(0.3)
        print("[host] 正在停止…")
        code = session.shutdown_core()
        print(f"[host] 内核退出码: {code}")
    finally:
        session.cleanup()
    return 0


# -- smoke 模式 -------------------------------------------------------------


def cmd_smoke(args):
    workdir = tempfile.mkdtemp(prefix="clashic-smoke-")
    home = os.path.join(workdir, "home")
    os.makedirs(home)
    with open(os.path.join(home, "config.yaml"), "w") as f:
        f.write(
            "port: 0\n"
            "socks-port: 7891\n"
            "mode: rule\n"
            "log-level: info\n"
            "external-controller: 127.0.0.1:9090\n"
            "dns:\n"
            "  enable: true\n"
            "  nameserver:\n"
            "    - 223.5.5.5\n"
            "proxies: []\n"
            "proxy-groups: []\n"
            "rules:\n"
            "  - MATCH,DIRECT\n"
        )
    checks = []

    def check(label, ok, detail=""):
        checks.append(ok)
        print(f"[{'通过' if ok else '失败'}] {label} {detail}")

    session = CoreSession(args.core)
    session.start()
    try:
        check("内核连接", session.proc.poll() is None)
        check("getIsInit=false", session.call("getIsInit") is False)
        check("validateConfig", session.call("validateConfig", os.path.join(home, "config.yaml")) == "")
        session.call("initClash", {"home-dir": home, "version": 1})
        check("initClash", session.call("getIsInit") is True)
        session.call("setupConfig", {"selected-map": {}, "test-url": "https://www.gstatic.com/generate_204"})
        session.call("startListener")
        proxies = session.call("getProxies")
        check("getProxies", isinstance(proxies, dict) and "proxies" in proxies)
        traffic = session.call("getTraffic", False)
        check("getTraffic", isinstance(traffic, dict))

        # 通过 SOCKS 端口走一次真实 HTTP（MATCH,DIRECT 直连规则）。
        # 纯标准库实现 SOCKS5 CONNECT，避免 PySocks 依赖。
        try:
            status = _socks5_http_check("127.0.0.1", 7891, "connectivitycheck.gstatic.com", 80)
            check("SOCKS 代理流量", status == 204, f"(HTTP {status})")
        except Exception as exc:  # noqa: BLE001
            check("SOCKS 代理流量", False, str(exc))

        code = session.shutdown_core()
        check("shutdown 干净退出", code == 0, f"(exit {code})")
    finally:
        if session.proc and session.proc.poll() is None:
            session.terminate()
        session.cleanup()
        shutil.rmtree(workdir, ignore_errors=True)

    ok = all(checks)
    print(f"\n冒烟结果: {sum(checks)}/{len(checks)} 项通过")
    return 0 if ok else 1


def main():
    parser = argparse.ArgumentParser(description="CLASHIC Linux 宿主")
    parser.add_argument("--core", default=DEFAULT_CORE, help="clashic-core 可执行文件路径")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_run = sub.add_parser("run", help="加载 Clash 配置并运行代理")
    p_run.add_argument("--config", required=True, help="Clash/Mihomo YAML 配置路径")
    p_run.add_argument("--home", default="~/.local/share/clashic", help="内核 home 目录（config.yaml 将复制到其中）")
    p_run.add_argument("--test-url", default="https://www.gstatic.com/generate_204", help="延迟测试 URL")

    sub.add_parser("smoke", help="端到端冒烟测试")

    args = parser.parse_args()
    if args.cmd == "run":
        sys.exit(cmd_run(args))
    sys.exit(cmd_smoke(args))


if __name__ == "__main__":
    main()
