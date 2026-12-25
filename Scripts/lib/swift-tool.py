#!/usr/bin/env python3
"""跑一条 Swift 工具链命令，用完自动清掉它的临时目录。所有脚本和临时编译都经这里：

  Scripts/lib/swift-tool.py swift build …      （平时用 Scripts/build.sh，它会经这里）
  Scripts/lib/swift-tool.py swiftc -typecheck 实验.swift
  Scripts/lib/swift-tool.py xcrun swiftc …

为什么要它：swift-driver 每次在 TMPDIR 建一个 TemporaryDirectory.XXXXXX 却不删，一次构建约 7 个，
本机系统临时目录攒到过 73,000 个，拖慢 Finder。上游没有开关。

怎么做：TMPDIR 指到本工作区的 .build/swift-tmp，持着这个目录的共享锁 exec 成真正的命令。pid、进程组、
信号、退出码都是命令自己的。另有一个脱离出去的子进程等到没人持锁时清空目录再退出，命令被 kill -9 也一样。
子进程自己没跑成（断电、被杀）时，残留只在 .build/swift-tmp，由本工作区下一条命令之后的清理带走。

不要改成每次一个随机目录：SwiftPM 把 .build 的构建锁放在 TMPDIR 里，目录不同就不再互斥（实测
build.db "database is locked"）；清单缓存键也含 TMPDIR，会每次重新求值并让共享的 manifest.db 一直变大。

TMPDIR 按工作区分开后，SwiftPM 护着共享下载缓存（~/Library/Caches/org.swift.swiftpm）的锁也跟着分开：几个新工作区
同时下载同一个二进制依赖会互相撞坏（实测冷缓存 9 次失败 3 次）。所以 swift build 之前先看依赖清单变没变，变了就
持着整台机器一把的锁单独解析一次。锁就加在那个缓存目录上，不另建文件。

它不选 SDK：构建走 Scripts/build.sh，直接编译自己带 -sdk。
只包编译，不包被测程序：命令结束后 TMPDIR 里的东西会被清掉。要留的产物写到明确的路径。
自测 Scripts/swift-tool-selftest.py 和规则 docs/specs/core/verification-discipline.md「Swift 临时目录」只在私有仓库。
"""

import fcntl
import hashlib
import os
import shutil
import signal
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
COMMANDS = ("swift", "swiftc", "xcrun")
PACKAGE_CACHE = Path.home() / "Library/Caches/org.swift.swiftpm"
RESOLVED_STAMP = ROOT / ".build/swift-tool-resolved"


def refusal(command):
    names = [os.path.basename(word) for word in command[:2]]
    if not names or names[0] not in COMMANDS:
        return "用法：Scripts/lib/swift-tool.py swift|swiftc|xcrun <参数>…（只跑 Swift 工具链，别的命令直接跑）"
    # xcrun 的选项（--sdk macosx）可以夹在前面，所以它要往后找 swift。
    words = command if names[0] == "xcrun" else command[:2]
    subcommand = next((after for word, after in zip(words, words[1:]) if os.path.basename(word) == "swift"), None)
    if subcommand in ("run", "test"):
        return (f"不经这里跑 swift {subcommand}：被测程序写进 TMPDIR 的东西会被清掉。先构建再直接运行产物：\n"
                "  Scripts/build.sh --product <名字>\n"
                "  .build/debug/<名字> <参数>…")
    return None


def open_directory():
    """打开（没有就建）.build/swift-tmp。任何一级是软链就报错：清理只能落在本工作区里。"""
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    descriptor = os.open(ROOT, flags)
    for name in (".build", "swift-tmp"):
        try:
            os.mkdir(name, dir_fd=descriptor)
        except FileExistsError:
            pass
        parent, descriptor = descriptor, os.open(name, flags, dir_fd=descriptor)
        os.close(parent)
    return descriptor


def clean_when_unused(directory):
    """在脱离出去的子进程里跑：等到没有任何命令持锁，清空目录。"""
    # 自己另开一份描述符等锁，并放掉继承来的一切：继承的那份会让共享锁放不掉，管道会让调用方等不到结尾。
    os.fchdir(directory)
    for descriptor in map(int, os.listdir("/dev/fd")):
        try:
            os.close(descriptor)
        except OSError:
            pass  # 列目录时自己开的那个，已经关了。
    for _ in range(3):
        os.open(os.devnull, os.O_RDWR)
    fcntl.flock(os.open(".", os.O_RDONLY), fcntl.LOCK_EX)
    # 只用相对路径，跟着打开的这个目录走：.build 被删掉重建后不会清到新目录。
    for entry in os.listdir("."):
        if os.path.isdir(entry) and not os.path.islink(entry):
            shutil.rmtree(entry, ignore_errors=True)
        else:
            os.unlink(entry)


def dependency_digest():
    digest = hashlib.sha256()
    for name in ("Package.swift", "Package.resolved"):
        path = ROOT / name
        digest.update(path.read_bytes() if path.exists() else b"")
    return digest.hexdigest()


def resolve_dependencies(directory):
    """依赖清单和上次解析成功时不同，就持机器锁解析一次。解析失败不在这里判，随后的 swift build 会报同一个错。"""
    if RESOLVED_STAMP.exists() and RESOLVED_STAMP.read_text() == dependency_digest():
        return
    PACKAGE_CACHE.mkdir(parents=True, exist_ok=True)
    lock = os.open(PACKAGE_CACHE, os.O_RDONLY)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("别的工作区正在下载依赖，等它结束。", file=sys.stderr)
        fcntl.flock(lock, fcntl.LOCK_EX)
    # 输出走 stderr：BIN=$(… --show-bin-path) 只该拿到路径。
    # 两把锁都传给它：本进程单独被杀时，它继续解析，锁要等它结束才放。
    resolved = subprocess.run(["swift", "package", "--package-path", str(ROOT), "resolve"], stdout=sys.stderr,
                              pass_fds=(directory, lock))
    os.close(lock)
    if resolved.returncode == 0:
        RESOLVED_STAMP.write_text(dependency_digest())


def main():
    # Python 启动时把 SIGPIPE 设成忽略、接管了 SIGINT；还原成默认，否则会随 exec 传给命令。
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    if signal.getsignal(signal.SIGINT) is signal.default_int_handler:
        signal.signal(signal.SIGINT, signal.SIG_DFL)
    command = sys.argv[1:]
    message = refusal(command)
    if message:
        print(message, file=sys.stderr)
        return 2
    try:
        directory = open_directory()
    except OSError as error:
        print(f"swift-tool：{ROOT}/.build/swift-tmp 不能用（{error.strerror}），没有运行。"
              "它和 .build 都必须是本工作区里的真目录，不能是软链。", file=sys.stderr)
        return 1
    fcntl.flock(directory, fcntl.LOCK_SH)
    # 两次 fork 加 setsid：清理进程不在调用方的进程组、会话和子孙里，按这些收尾的脚本看不到它。
    child = os.fork()
    if child == 0:
        os.setsid()
        try:
            if os.fork() == 0:
                clean_when_unused(directory)
        finally:
            os._exit(0)
    os.waitpid(child, 0)
    os.set_inheritable(directory, True)
    os.environ["TMPDIR"] = str(ROOT / ".build/swift-tmp")
    # 带 --scratch-path 的是冒烟脚本里的临时小包，不是本仓库。
    if command[:2] == ["swift", "build"] and "--scratch-path" not in command and (ROOT / "Package.swift").exists():
        try:
            resolve_dependencies(directory)
        except OSError as error:
            print(f"swift-tool：解析依赖没跑成（{error}）。需要能写 {PACKAGE_CACHE} 和 {ROOT}/.build，并且 PATH 里有 swift。",
                  file=sys.stderr)
            return 1
    try:
        os.execvp(command[0], command)
    except OSError as error:
        print(f"swift-tool：运行不了 {command[0]}（{error.strerror}）", file=sys.stderr)
        return 127


if __name__ == "__main__":
    sys.exit(main())
