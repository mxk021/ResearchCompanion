// Optional recovery only for the unmodified 0.1.7 extension, after rollback.
// Run inside Zotero's Run JavaScript window with "Run as async function" enabled.
// This file is not loaded by the extension or the app.
const status = Zotero.ResearchCompanionContextBridgeStatus;
const port = Number(Zotero.Server.port);
const route = "/dsh-companion/context";
function ready() {
    return status && status.version === "0.1.7" && status.phase === "ready" &&
        Zotero.ResearchCompanionContextBridgeStatus === status &&
        Number.isInteger(port) && port > 0 && port <= 65535 &&
        Number(Zotero.Server.port) === port && typeof Zotero.Server.Endpoints[route] === "function";
}
if (!ready()) return "未修改。请检查 0.1.7 是否已启用且本机服务已就绪。";
const dir = PathUtils.join(Zotero.Profile.dir, "dsh-companion-bridge");
const path = PathUtils.join(dir, "pairing.json");
function privateStorage() {
    const parent = Zotero.File.pathToFile(dir);
    const file = Zotero.File.pathToFile(path);
    const isPrivate = item => Number.isInteger(item.permissions) && (item.permissions & 0o077) === 0;
    return !parent.isSymlink() && parent.isDirectory() && isPrivate(parent) &&
        !file.isSymlink() && file.isFile() && isPrivate(file) &&
        file.fileSize > 0 && file.fileSize <= 4096;
}
try {
    if (!privateStorage()) return "未修改。配对记录缺失或不安全。";
    const raw = await IOUtils.readUTF8(path);
    const record = JSON.parse(raw);
    if (record?.version !== 1 || typeof record.token !== "string" || !/^[0-9a-f]{64}$/.test(record.token) ||
        !/^http:\/\/127\.0\.0\.1:[1-9]\d{0,4}\/dsh-companion\/context$/.test(record.endpoint)) {
        return "未修改。配对记录格式异常。";
    }
    const endpoint = "http://127.0.0.1:" + port + route;
    if (record.endpoint === endpoint) return "配对端口已匹配。";
    if (await IOUtils.readUTF8(path) !== raw || !ready() || !privateStorage()) {
        return "未修改。服务或配对记录已变化。";
    }
    const tmpPath = PathUtils.join(dir, ".pairing-" + crypto.randomUUID() + ".tmp");
    await IOUtils.writeUTF8(path, JSON.stringify({ ...record, endpoint }, null, 2), { tmpPath, mode: "overwrite" });
    await IOUtils.setPermissions(path, 0o600);
    if (ready() && privateStorage()) {
        const check = JSON.parse(await IOUtils.readUTF8(path));
        if (check.endpoint === endpoint && check.token === record.token) return "端口已修复，原配对密钥已沿用。请重新取词。";
    }
} catch (_) { /* Do not expose any file contents, paths or secrets. */ }
return "未能确认配对状态。请恢复 0.1.9 并重试。";
