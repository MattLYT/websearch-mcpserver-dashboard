"""Local password setup; credentials never enter command arguments or output."""

import copy
import hashlib
import http.client
import os
from pathlib import Path
import queue
import shutil
import subprocess
import threading
import tkinter as tk
from tkinter import ttk
import uuid
from datetime import datetime

import yaml


ROOT = Path(__file__).resolve().parents[2]
CONFIG = ROOT / "runtime/config/config.yaml"
OVERLAY = CONFIG.with_name("dashboard.yaml")
PWSH = ROOT / "runtime/bin/pwsh-7.6.9/pwsh.exe"


class SetupError(Exception):
    pass


class UniqueLoader(yaml.SafeLoader):
    def construct_mapping(self, node, deep=False):
        keys = [self.construct_object(key, deep=deep) for key, _ in node.value]
        if len(set(keys)) != len(keys):
            raise SetupError("配置含重复字段，请先检查配置。")
        return super().construct_mapping(node, deep=deep)


def load_config(data):
    try:
        result = yaml.load(data.decode("utf-8-sig"), Loader=UniqueLoader)
        if not isinstance(result, dict):
            raise ValueError()
        return result
    except Exception:
        raise SetupError("配置无法安全解析；尚未修改配置。") from None


def password_config(original, password):
    """Edit exact YAML nodes, preserving every other value and comment."""
    before = load_config(original)
    text = original.decode("utf-8-sig")
    try:
        root = yaml.compose(text)
        dashboard = next(value for key, value in root.value if key.value == "dashboard")
        if not isinstance(dashboard, yaml.MappingNode) or dashboard.flow_style:
            raise ValueError()
        digest = hashlib.sha256(password.encode("utf-8")).hexdigest()
        edits = []
        found_hash = False
        for key, value in dashboard.value:
            if key.value in ("admin_password", "admin_password_sha256"):
                if not isinstance(value, yaml.ScalarNode):
                    raise ValueError()
                replacement = '""' if key.value == "admin_password" else '"' + digest + '"'
                edits.append((value.start_mark.index, value.end_mark.index, replacement))
                found_hash |= key.value == "admin_password_sha256"
        if not found_hash:
            first_key = dashboard.value[0][0]
            position = text.rfind("\n", 0, first_key.start_mark.index) + 1
            indent = " " * first_key.start_mark.column
            newline = "\r\n" if "\r\n" in text else "\n"
            edits.append((position, position, indent + 'admin_password_sha256: "' + digest + '"' + newline))
        for start, end, replacement in sorted(edits, reverse=True):
            text = text[:start] + replacement + text[end:]
        updated = text.encode("utf-8")
        if original.startswith(b"\xef\xbb\xbf"):
            updated = b"\xef\xbb\xbf" + updated
        expected = copy.deepcopy(before)
        expected["dashboard"]["admin_password_sha256"] = digest
        if "admin_password" in expected["dashboard"]:
            expected["dashboard"]["admin_password"] = ""
        if load_config(updated) != expected:
            raise ValueError()
        return updated
    except Exception:
        raise SetupError("配置格式不适合自动修改；尚未修改配置。") from None


def maintenance(name):
    try:
        subprocess.run(
            [str(PWSH), "-NoLogo", "-NoProfile", "-File", str(ROOT / "ops/windows" / name)],
            cwd=ROOT, capture_output=True, check=True, timeout=210,
            creationflags=subprocess.CREATE_NO_WINDOW,
        )
    except Exception:
        raise SetupError("服务启停未完成，请通过项目维护脚本检查状态。") from None


def auth_status(password, username, token):
    connection = http.client.HTTPConnection("127.0.0.1", 8348, timeout=5)
    try:
        headers = {"Content-Type": "application/json", "X-Admin-Password": password.encode("utf-8")}
        if username:
            headers["X-Admin-User"] = username.encode("utf-8")
        if token:
            headers["Authorization"] = ("Bearer " + token).encode("utf-8")
        # An empty change set reaches validation after authentication, then
        # returns 400 without updating settings or clearing the cache.
        connection.request("POST", "/__admin/api/settings", body=b"{}", headers=headers)
        response = connection.getresponse()
        response.read()
        return response.status
    finally:
        connection.close()


def replace_config(data):
    temporary = OVERLAY.with_name(".dashboard-password-" + uuid.uuid4().hex + ".tmp")
    try:
        temporary.write_bytes(data)
        if temporary.read_bytes() != data:
            raise SetupError("配置读回校验失败。")
        os.replace(temporary, OVERLAY)
        if OVERLAY.read_bytes() != data:
            raise SetupError("配置读回校验失败。")
    finally:
        temporary.unlink(missing_ok=True)


def apply_password(password, report):
    main = load_config(CONFIG.read_bytes())
    dash = main.get("dashboard") or {}
    custom = os.environ.get("WEBSEARCH_DASHBOARD_CONFIG") or dash.get("config_path")
    if custom:
        resolved = Path(custom)
        if not resolved.is_absolute():
            resolved = CONFIG.parent / resolved
        if resolved.resolve() != OVERLAY.resolve():
            raise SetupError("当前部署使用其他 Dashboard 配置，请先核对维护路径。")
    if dash.get("admin_password"):
        raise SetupError("主配置仍有明文密码，请先将其迁至独立 Dashboard 配置。")
    original = OVERLAY.read_bytes()
    overlay = load_config(original)["dashboard"]
    updated = password_config(original, password)
    backup = ROOT / "runtime/backups" / ("password-" + datetime.now().strftime("%Y%m%d-%H%M%S-") + uuid.uuid4().hex[:8])
    backup.mkdir(parents=True)
    backup_file = backup / "dashboard.yaml"
    shutil.copy2(OVERLAY, backup_file)
    if backup_file.read_bytes() != original:
        raise SetupError("备份读回校验失败；尚未修改配置。")
    report("正在重启服务，请稍候…")
    maintenance("Stop-WebSearch.ps1")
    try:
        if OVERLAY.read_bytes() != original:
            raise SetupError("配置已被其他程序修改，已停止本次设置。")
        replace_config(updated)
        maintenance("Start-WebSearch.ps1")
        username = overlay.get("admin_username") or dash.get("admin_username") or ""
        token = os.environ.get("WEBSEARCH_TOKEN") or main.get("token") or ""
        if auth_status(password, username, token) != 400 or auth_status("", username, token) != 403:
            raise SetupError("新密码验证未通过。")
    except Exception:
        try:
            current = OVERLAY.read_bytes()
            if current == updated:
                maintenance("Stop-WebSearch.ps1")
                replace_config(original)
            elif current != original:
                raise SetupError("配置已被其他程序修改。")
            maintenance("Start-WebSearch.ps1")
        except Exception:
            raise SetupError("设置未完成。原配置备份位于 runtime/backups/" + backup.name + "，请检查服务状态。") from None
        raise SetupError("设置未完成，原配置和服务已恢复。") from None


def main():
    window = tk.Tk()
    window.title("设置 WebSearch 管理密码")
    window.resizable(False, False)
    window.geometry("440x270")
    window.attributes("-topmost", True)
    frame = ttk.Frame(window, padding=24)
    frame.pack(fill="both", expand=True)
    ttk.Label(frame, text="输入新密码后，点击“设置并生效”。").pack(anchor="w", pady=(0, 12))
    entries = []
    for label in ("新密码", "再次输入"):
        row = ttk.Frame(frame)
        row.pack(fill="x", pady=5)
        ttk.Label(row, text=label, width=10).pack(side="left")
        entry = ttk.Entry(row, show="●", width=34)
        entry.pack(side="left", fill="x", expand=True)
        entries.append(entry)
    status = tk.StringVar(value="自动备份配置；只保存密码哈希。")
    ttk.Label(frame, textvariable=status, wraplength=390).pack(anchor="w", pady=12)
    events = queue.Queue()

    def submit():
        password = entries[0].get()
        if not password or password != entries[1].get():
            status.set("请两次输入相同的非空密码。")
            return
        if password != password.strip() or any(ord(char) < 32 or ord(char) == 127 for char in password):
            status.set("密码首尾请勿留空格，也不要包含控制字符。")
            return
        for entry in entries:
            entry.delete(0, "end")
            entry.configure(state="disabled")
        button.configure(state="disabled")
        window.protocol("WM_DELETE_WINDOW", lambda: None)
        status.set("正在备份配置…")

        def worker():
            try:
                apply_password(password, lambda text: events.put(("status", text)))
                events.put(("done", "密码已生效，服务和密码验证均通过。"))
            except SetupError as error:
                events.put(("error", str(error)))
            except Exception:
                events.put(("error", "设置未完成；请检查配置及维护脚本。"))

        threading.Thread(target=worker, daemon=True).start()

    def poll():
        try:
            while True:
                kind, text = events.get_nowait()
                status.set(text)
                if kind != "status":
                    window.protocol("WM_DELETE_WINDOW", window.destroy)
                    button.configure(text="关闭", state="normal", command=window.destroy)
        except queue.Empty:
            pass
        window.after(100, poll)

    button = ttk.Button(frame, text="设置并生效", command=submit)
    button.pack(anchor="e")
    entries[0].focus_set()
    window.bind("<Return>", lambda event: button.invoke())
    poll()
    window.mainloop()


if __name__ == "__main__":
    main()
