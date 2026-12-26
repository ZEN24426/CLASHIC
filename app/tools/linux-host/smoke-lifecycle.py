#!/usr/bin/env python3
"""最小可复现 10 轮启停冒烟（动态端口，仅 127.0.0.1）。

每轮：startListener -> REST /version == 1.0.0 + SOCKS5 回环握手 -> 观察 core fd 数 -> stopListener，
随后确认监听端口关闭、core 进程仍存活。结束后 shutdown 并清理临时目录。
"""
import argparse
import json
import os
import shutil
import socket
import sys
import tempfile
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
# 目录名带连字符，按文件路径加载 clashic-host.py
import importlib.util

_spec = importlib.util.spec_from_file_location(
    "clashic_host", os.path.join(os.path.dirname(os.path.abspath(__file__)), "clashic-host.py")
)
ch = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ch)

ROUNDS = 10


def pick_port():
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def wait_port_open(port, deadline=5.0):
    end = time.time() + deadline
    while time.time() < end:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.3):
                return True
        except OSError:
            time.sleep(0.05)
    return False


def wait_port_closed(port, deadline=5.0):
    end = time.time() + deadline
    while time.time() < end:
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.settimeout(0.2)
        try:
            rc = s.connect_ex(("127.0.0.1", port))
        finally:
            s.close()
        if rc != 0:
            return True
        time.sleep(0.05)
    return False


def check_version(port, want="1.0.0", deadline=5.0):
    url = f"http://127.0.0.1:{port}/version"
    last = ""
    end = time.time() + deadline
    while time.time() < end:
        try:
            with urllib.request.urlopen(url, timeout=1.0) as r:
                body = r.read().decode("utf-8", errors="replace")
            obj = json.loads(body)
            ver = obj.get("version") if isinstance(obj, dict) else None
            if ver == want:
                return True, body
            last = f"version={ver!r} body={body[:120]!r}"
        except Exception as e:
            last = f"{type(e).__name__}: {e}"
        time.sleep(0.05)
    return False, last


def check_socks_handshake(port, deadline=3.0):
    end = time.time() + deadline
    last = ""
    while time.time() < end:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.5) as s:
                s.settimeout(0.5)
                s.sendall(b"\x05\x01\x00")
                rep = s.recv(2)
                if rep == b"\x05\x00":
                    return True, ""
                last = f"reply={rep!r}"
        except OSError as e:
            last = f"{type(e).__name__}: {e}"
        time.sleep(0.05)
    return False, last


def fd_count(pid):
    try:
        return len(os.listdir(f"/proc/{pid}/fd"))
    except FileNotFoundError:
        return -1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--core", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "build-linux", "clashic-core"))
    args = ap.parse_args()
    workdir = tempfile.mkdtemp(prefix="clashic-lifecycle-")
    home = os.path.join(workdir, "home")
    os.makedirs(home)
    session = None
    try:
        # 同时占住两个临时端口直到写配置前一刻，避免两次 pick 撞号。
        probes = []
        for _ in range(2):
            s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            s.bind(("127.0.0.1", 0))
            probes.append(s)
        mixed_port = probes[0].getsockname()[1]
        ctl_port = probes[1].getsockname()[1]
        for s in probes:
            s.close()
        with open(os.path.join(home, "config.yaml"), "w") as f:
            f.write(
                f"mixed-port: {mixed_port}\n"
                "mode: rule\n"
                "log-level: warning\n"
                f"external-controller: 127.0.0.1:{ctl_port}\n"
            )
        session = ch.CoreSession(os.path.abspath(args.core))
        session.start()
        pid = session.proc.pid
        session.call("initClash", {"home-dir": home, "version": 1})
        session.call("setupConfig", {"selected-map": {}, "test-url": "https://www.gstatic.com/generate_204"})
        base_fd = fd_count(pid)
        post_stop_fds = []
        post_start_fds = []
        for i in range(1, ROUNDS + 1):
            if session.proc.poll() is not None:
                raise RuntimeError(f"第 {i} 轮前 core 已退出: {session.proc.returncode}")
            started = session.call("startListener")
            if started is not True:
                raise RuntimeError(f"第 {i} 轮 startListener 返回 {started!r}")
            ok, detail = check_version(ctl_port)
            if not ok:
                raise RuntimeError(f"第 {i} 轮 /version 校验失败: {detail}")
            ok, detail = check_socks_handshake(mixed_port)
            if not ok:
                raise RuntimeError(f"第 {i} 轮回环 SOCKS5 握手失败: {detail}")
            if i == 2:
                # 配置切换：运行中改写配置并 setupConfig -> EmbedController.Reload 全链。
                with open(os.path.join(home, "config.yaml"), "w") as f:
                    f.write(
                        f"mixed-port: {mixed_port}\n"
                        "mode: rule\n"
                        "log-level: info\n"
                        f"external-controller: 127.0.0.1:{ctl_port}\n"
                    )
                session.call("setupConfig", {"selected-map": {}, "test-url": "https://www.gstatic.com/generate_204"})
                ok, detail = check_version(ctl_port)
                if not ok:
                    raise RuntimeError(f"第 {i} 轮 reload 后 /version 校验失败: {detail}")
                # 运行中重复 startListener 走 reload 语义，不得二次装配或损坏状态。
                if session.call("startListener") is not True:
                    raise RuntimeError(f"第 {i} 轮运行中重复 startListener 失败")
                ok, detail = check_version(ctl_port)
                if not ok:
                    raise RuntimeError(f"第 {i} 轮重复 start 后 /version 校验失败: {detail}")
            # 启动后异步组件可能短暂持有临时 fd，待其收敛后再计数；泄漏以 stop 后常驻计数为准。
            time.sleep(0.1)
            start_fd = fd_count(pid)
            if start_fd < 0:
                raise RuntimeError(f"第 {i} 轮 core 已消失")
            post_start_fds.append(start_fd)
            stopped = session.call("stopListener")
            if stopped is not True:
                raise RuntimeError(f"第 {i} 轮 stopListener 返回 {stopped!r}")
            if i == 3:
                # 重复 Stop 幂等：Stop 后再 Stop 不得双重释放/损坏状态。
                if session.call("stopListener") is not True:
                    raise RuntimeError(f"第 {i} 轮重复 stopListener 失败")
            if not wait_port_closed(ctl_port):
                raise RuntimeError(f"第 {i} 轮外部控制器端口 {ctl_port} 未关闭")
            # 内核 v1.0.0 的 Stop 收尾清单覆盖 TUN / executor.Shutdown / REST 控制器；
            # 代理入站监听按既有语义留待下次 ApplyConfig 复用（不在 EmbedController 收尾项内）。
            time.sleep(0.1)
            stop_fd = fd_count(pid)
            if stop_fd < 0:
                raise RuntimeError(f"第 {i} 轮 stop 后 core 消失")
            post_stop_fds.append(stop_fd)
            if session.proc.poll() is not None:
                raise RuntimeError(f"第 {i} 轮后 core 崩溃: {session.proc.returncode}")
            print(f"ROUND {i}: OK version=1.0.0 socks=ok fd_start={start_fd} fd_stop={stop_fd}")
        # 无 fd 增长：停止后 fd 数不得高于首轮停止后；启动后也不得高于首轮启动后。
        if any(v > post_stop_fds[0] for v in post_stop_fds[1:]):
            raise RuntimeError(f"stop 后 fd 增长: {post_stop_fds}")
        if any(v > post_start_fds[0] for v in post_start_fds[1:]):
            raise RuntimeError(f"start 后 fd 增长: {post_start_fds}")
        code = session.shutdown_core()
        if code != 0:
            raise RuntimeError(f"shutdown 退出码 {code}")
        print(f"SMOKE: OK 轮数 {ROUNDS}｜动态端口 mixed={mixed_port} ctl={ctl_port}｜"
              f"base_fd={base_fd} post_stop_fds={post_stop_fds}｜version=1.0.0｜shutdown_rc=0")
        return 0
    finally:
        if session is not None:
            if session.proc is not None and session.proc.poll() is None:
                session.terminate()
            session.cleanup()
        shutil.rmtree(workdir, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
