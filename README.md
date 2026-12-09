# luci-app-nfs（NFSv4 版）

替代 OpenWrt/ImmortalWrt feeds 里的 `luci-app-nfs`。原版只支持 NFSv3 语义，
在 25.12 上既装不上（依赖 v3 包会顶掉 v4），装上也不生效。

## 为什么需要这个改造

| 问题 | 原版行为 | 后果 |
|---|---|---|
| 依赖 | `+nfs-utils +nfs-kernel-server`（v3 变体） | 两包带 `CONFLICTS:=nfs-*-v4`，装了就把 v4 顶掉 |
| 生成 exports | `echo "$path\t$clients($options)" >> /etc/exports` | 没有 `fsid=0` 伪根，NFSv4 拒绝导出 |
| 生效方式 | 调 `/etc/init.d/nfs reload` | 25.12 的服务脚本叫 `nfsd`，且**没有 reload 动作** |
| 幂等 | `restart()` 里 `echo > /etc/exports` 后追加 | 多个共享顺序不定、注释丢失 |

NFSv4 在 OpenWrt 21.02+ 的硬性要求：

```
1. 必须有且只有一个 fsid=0 的伪根；
2. 每个共享必须有唯一 fsid（1-255）；
3. 伪根所在文件系统必须支持导出 —— overlay / tmpfs / squashfs 都不行。
```

第 3 条是设备差异的根源：OneCloud 的 `/` 是 ext4（可导出），R68S 的 `/` 是
overlayfs（不可导出）。所以本包内置检测，伪根不可导出时拒绝生成并写日志，
而不是生成一份看着正常、挂载必失败的 exports。

## 本包做了什么

| 文件 | 作用 |
|---|---|
| `root/usr/sbin/nfs-v4-gen` | uci → `/etc/exports`，自动分配 fsid、检测伪根可导出性、清洗重复的 `fsid=`/`nohide` |
| `root/etc/init.d/nfs` | `START=45` 开机先生成导出（`--gen-only`，不抢 nfsd 的启动），再处理客户端挂载 |
| `luasrc/model/cbi/nfs.lua` | 伪根 / 共享 / 客户端挂载三块，页面顶部实时显示伪根文件系统是否可导出 |
| `Makefile` | 依赖改为 `nfs-utils-v4` + `nfs-kernel-server-v4` |

## 兼容旧配置（重要）

老的 `/etc/config/nfs` 通常把 `fsid=0`、`nohide`、`no_root_squash` 直接写在
share 的 `options` 里，伪根就是那条 `fsid=0` 的共享。首次运行且 `globals` 段
不存在时，生成器会：

1. 自动找出 `fsid=0` 那条共享，把它的 `path`/`clients`/`options` 接过来作为伪根；
2. 从其他共享的 options 里剥掉 `fsid=*` 与 `nohide`，再按顺序重新分配 fsid。

实测 OneCloud 迁移前后导出等价（仅补上了规范要求的 fsid=1/2）：

```
改前：/mnt      172.16.1.1(rw,sync,no_subtree_check,fsid=0,no_root_squash)
     /mnt/sda1 172.16.1.1(rw,sync,no_subtree_check,no_root_squash,nohide)
改后：/mnt      172.16.1.1(rw,sync,no_subtree_check,no_root_squash,fsid=0)
     /mnt/sda1 172.16.1.1(rw,sync,no_subtree_check,no_root_squash,fsid=1,nohide)
```

## 部署（两个固件仓）

`diy-part2.sh` 里在 `./scripts/feeds update` 之后、`install` 之前：

```sh
rm -rf feeds/luci/applications/luci-app-nfs
git clone --depth 1 https://github.com/2286927/luci-app-nfs package/luci-app-nfs
```

`config` 里勾：

```
CONFIG_PACKAGE_luci-app-nfs=y
CONFIG_PACKAGE_nfs-kernel-server-v4=y
CONFIG_PACKAGE_nfs-utils-v4=y
# CONFIG_PACKAGE_nfs-kernel-server is not set
```

## 已知限制

- **overlayfs 不能做 NFSv4 服务端**：`/` 是 overlayfs，内核禁止导出。页面会红字提示，
  生成器也不会写出无效导出。它的用途是客户端挂载（`mount` 段照常可用）。
- 伪根固定只读（可配 `globals.pseudo_options` 覆盖），客户端写入走子共享。
- 只做 NFSv4。需要 v3 并存时不要装本包。
