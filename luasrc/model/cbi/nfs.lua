local fs  = require "nixio.fs"
local sys = require "luci.sys"

-- 取目录所在文件系统类型（最长匹配挂载点）
local function fs_type_of(dir)
	local best, bestlen = nil, -1
	local fp = io.open("/proc/mounts", "r")
	if not fp then return nil end
	for line in fp:lines() do
		local _dev, mp, fstype = line:match("^(%S+)%s+(%S+)%s+(%S+)")
		if mp then
			local hit = (mp == "/" and dir:sub(1, 1) == "/")
				or mp == dir
				or dir:sub(1, #mp + 1) == mp .. "/"
			if hit and #mp > bestlen then
				bestlen, best = #mp, fstype
			end
		end
	end
	fp:close()
	return best
end

local BAD_FS = {
	overlay = true, overlayfs = true, tmpfs = true, ramfs = true,
	squashfs = true, proc = true, sysfs = true
}

-- HTML 转义：伪根路径/客户端来自配置，可能含 & < > 等字符
local function esc(text)
	return (tostring(text or ""):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

-- UCI 布尔值（与 /lib/functions.sh 的 config_get_bool 同义）
local function truthy(v)
	if v == nil then return false end
	v = tostring(v):lower()
	return v == "1" or v == "yes" or v == "on" or v == "true" or v == "enabled"
end

-- 伪根判定，必须与 /usr/sbin/nfs-v4-gen 的 detect_root 保持一致：
--   1) globals.pseudo_root 非空 -> 用它；
--   2) 否则遍历 share：只看 enabled=1 的、options 里含 fsid=0 的，
--      且最后一个生效（生成器 config_foreach 会逐个覆盖前面的）；
--   3) 一个都没有 -> /mnt + clients=*。
-- 返回 root, clients, source；source 为 "globals" / "share" / "default"。
local function pseudo_root_of(cursor)
	local root    = cursor:get("nfs", "globals", "pseudo_root")
	local clients = cursor:get("nfs", "globals", "pseudo_clients")

	if root ~= nil and root ~= "" then
		return root, clients or "", "globals"
	end

	local found = false
	root, clients = "/mnt", ""

	cursor:foreach("nfs", "share", function(sec)
		if not truthy(sec.enabled) then return end
		local opts = sec.options or ""
		if ("," .. opts .. ","):find(",fsid=0,", 1, true) then
			root    = sec.path or ""
			clients = sec.clients or "*"
			found   = true
		end
	end)

	if clients == nil or clients == "" then clients = "*" end
	return root, clients, (found and "share" or "default")
end

-- 把伪根判定结果渲染成提示：绿=可导出，红=保存后不会生成任何导出
local function pseudo_state_html(cursor)
	local root, clients, source = pseudo_root_of(cursor)

	local origin = translate("（来自「全局设置」）")
	if source == "share" then
		origin = translate("（由带 fsid=0 的共享推断）")
	elseif source == "default" then
		origin = translate("（默认值）")
	end

	local color, body
	if root == nil or root == "" then
		color = "#c0392b"
		body  = translate("⚠ 未能确定伪根：带 <code>fsid=0</code> 的共享没有填写目录，" ..
			"保存后不会生成任何导出。")
	elseif fs.stat(root, "type") ~= "dir" then
		color = "#c0392b"
		body  = string.format(translate(
			"⚠ 当前伪根 <b>%s</b> 不存在或不是目录%s，保存后不会生成任何导出。"), esc(root), origin)
	else
		local ptype = fs_type_of(root) or ""
		if ptype == "" then
			color = "#c0392b"
			body  = string.format(translate(
				"⚠ 无法识别当前伪根 <b>%s</b> 所在的文件系统%s，保存后不会生成任何导出。"), esc(root), origin)
		elseif BAD_FS[ptype] then
			color = "#c0392b"
			body  = string.format(translate(
				"⚠ 当前伪根 <b>%s</b> 位于 <b>%s</b> 文件系统%s，该类型<b>不支持 NFS 导出</b>，" ..
				"保存后不会生成任何导出。请改为 ext4/f2fs 分区上的目录（例如 <code>/mnt/mmcblk0p1</code>）。"),
				esc(root), esc(ptype), origin)
		else
			color = "#27ae60"
			body  = string.format(translate(
				"✔ 当前伪根 <b>%s</b> 位于 <b>%s</b> 文件系统%s，可用于 NFSv4 导出。"), esc(root), esc(ptype), origin)
				.. string.format(translate("允许的客户端：<b>%s</b>。"), esc(clients))
		end
	end

	return "<div style='color:" .. color .. ";font-size:13px;line-height:1.7;padding:6px 0'>" ..
		body .. "</div>"
end

m = Map("nfs", translate("NFSv4 管理"),
	translate("管理 NFSv4 共享导出与客户端挂载。NFSv4 只认 /etc/exports，" ..
		"且必须有 fsid=0 伪根；点「保存并应用」后会自动生成该文件并重启 nfsd。"))

-- ── 伪根状态（独立区块，不依赖 globals 段是否存在）──────────
s = m:section(SimpleSection, translate("伪根状态"),
	translate("客户端看到的 NFSv4 根目录是否可用。判断逻辑与生成器 nfs-v4-gen 一致：" ..
		"没有「全局设置」时自动从带 fsid=0 的共享推断。"))
s.anonymous = true

st = s:option(DummyValue, "_pseudo_state")
st.rawhtml = true
st.cfgvalue = function()
	-- 每次渲染现算，不复用 m.uci：Map.parse 结束时会 unload 掉它，
	-- 这里自己开一个 cursor 读当前 /etc/config/nfs 最稳妥。
	local uci = require("luci.model.uci").cursor()
	return pseudo_state_html(uci)
end

-- ── 全局：伪根 ──────────────────────────────────────────────
s = m:section(TypedSection, "globals", translate("全局设置"),
	translate("NFSv4 必须有一个 fsid=0 的根目录，所有共享都挂在它下面。" ..
		"留空则按上面的规则自动推断。"))
s.anonymous = true
s.addremove = false

pr = s:option(Value, "pseudo_root", translate("伪根目录"),
	translate("客户端看到的根。例如伪根为 /mnt、共享为 /mnt/sda1 时，" ..
		"客户端挂载路径写 服务器:/sda1（不是 /mnt/sda1）。"))
pr.default  = "/mnt"
pr.datatype = "directory"
pr.rmempty  = false

pc = s:option(Value, "pseudo_clients", translate("伪根允许的客户端"),
	translate("伪根固定只读，建议保持 *。真正的读写权限由各共享的客户端与选项控制。"))
pc.default = "*"
pc.rmempty = false

po = s:option(Value, "pseudo_options", translate("伪根导出选项"),
	translate("留空=自动：沿用原 fsid=0 那条共享的选项；若没有则用 ro,sync,no_subtree_check。" ..
		"伪根一般保持只读，客户端写入走下面的子共享。"))
po.placeholder = "ro,sync,no_subtree_check"
po.optional    = true
po.rmempty     = true

-- ── 共享（导出）──────────────────────────────────────────
s = m:section(TypedSection, "share", translate("共享目录"),
	translate("要导出给其他机器的目录。每个共享会被自动分配唯一的 fsid。"))
s.anonymous = true
s.addremove  = true
s.template   = "cbi/tblsection"

en = s:option(Flag, "enabled", translate("启用"))
en.default = "1"
en.rmempty = false

pa = s:option(Value, "path", translate("目录"),
	translate("必须位于伪根之下。"))
pa.placeholder = "/mnt/sda1"
pa.datatype    = "directory"
pa.rmempty     = false

cl = s:option(Value, "clients", translate("客户端"),
	translate("单个 IP、网段或 *。多个用空格分隔。"))
cl.placeholder = "192.168.1.0/24"
cl.default     = "*"
cl.rmempty     = false

op = s:option(Value, "options", translate("导出选项"),
	translate("常用：rw 读写、ro 只读、sync 同步写、no_subtree_check 提升性能。" ..
		"客户端以 root 写入时必须加 no_root_squash，否则 root 会被映射成匿名用户而写不进去。"))
op.placeholder = "rw,sync,no_subtree_check"
op.default     = "rw,sync,no_subtree_check"
op.rmempty     = false

fi = s:option(Value, "fsid", translate("fsid"),
	translate("留空则自动分配（推荐）。范围 1-255，重复时也会自动改分配。"))
fi.datatype    = "range(1,255)"
fi.placeholder = translate("自动")
fi.optional    = true
fi.rmempty     = true

-- ── 客户端挂载点 ─────────────────────────────────────────
c = m:section(TypedSection, "mount", translate("挂载其他机器的 NFS"),
	translate("把远端 NFS 共享挂到本机。NFSv4 请用 vers=4.1 与伪根相对路径。"))
c.anonymous = true
c.addremove  = true
c.template   = "cbi/tblsection"

en = c:option(Flag, "enabled", translate("启用"))
en.default = "1"
en.rmempty = false

sr = c:option(Value, "source", translate("来源"),
	translate("格式 服务器:路径。NFSv4 下路径从伪根算起，如 172.16.1.2:/sda1。"))
sr.placeholder = "172.16.1.2:/sda1"
sr.rmempty     = false

tg = c:option(Value, "target", translate("挂载点"))
tg.placeholder = "/mnt/nfs_sda1"
tg.datatype    = "directory"
tg.rmempty     = false

op = c:option(Value, "options", translate("挂载选项"))
op.placeholder = "vers=4.1,rw,proto=tcp,hard,timeo=200,retrans=2"
op.default     = "vers=4.1,rw,proto=tcp,hard,timeo=200,retrans=2"
op.rmempty     = false

de = c:option(Value, "delay", translate("延迟(秒)"))
de.placeholder = "0"
de.datatype    = "uinteger"
de.optional    = true
de.rmempty     = true

if fs.access("/etc/config/fstab") then
	pa.titleref = luci.dispatcher.build_url("admin", "system", "mounts")
	tg.titleref = luci.dispatcher.build_url("admin", "system", "mounts")
end

-- ── 预览当前生成的 exports ─────────────────────────────────
s = m:section(SimpleSection, translate("当前 /etc/exports"))
s.anonymous = true

dv = s:option(DummyValue, "_exports")
dv.rawhtml = true
dv.cfgvalue = function()
	local body = fs.readfile("/etc/exports") or translate("（尚未生成）")
	body = body:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
	return "<pre style='white-space:pre-wrap;font-size:12px;line-height:1.5'>" ..
		body .. "</pre>"
end

-- ── 保存并应用：先提交，再生成 exports ──────────────────────
-- 不能用 luci.http.formvalue("cbi.apply")：模型加载（渲染）阶段表单还没写进
-- UCI —— luci-compat 的 Map.parse 在 apply_on_parse 为 nil 时不会 commit，
-- 真正落盘由页面后续的 uci apply 完成，生成器只会读到上一次的旧配置。
-- on_after_commit 只在「保存并应用」时触发（普通「保存」不触发），在这里
-- 先把本次改动 commit 掉再调用生成器，保证它读到的是新配置。
function m.on_after_commit(self)
	if self.uci and self.config then
		local ok = pcall(function() self.uci:commit(self.config) end)
		if not ok then
			sys.call("logger -t luci-app-nfs 'commit before nfs-v4-gen failed'")
		end
	end
	sys.call("/usr/sbin/nfs-v4-gen >/dev/null 2>&1")
end

return m
