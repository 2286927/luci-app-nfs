#
# Copyright (C) 2016-2026 OpenWrt.org
#
# This is free software, licensed under the Apache License, Version 2.0 .
#

include $(TOPDIR)/rules.mk

PKG_VERSION:=1.0.0
PKG_RELEASE:=1

LUCI_TITLE:=LuCI support for NFSv4 (kernel server exports + client mounts)
LUCI_DEPENDS:=+luci-compat +nfs-utils-v4 +nfs-kernel-server-v4 +mount-utils
LUCI_PKGARCH:=all
PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=2286927

# Use the feeds path: with the package checked out to package/luci-app-nfs the
# old relative `include ../../luci.mk` resolved to $(TOPDIR)/luci.mk (missing),
# so the package was never registered and `make defconfig` silently dropped
# CONFIG_PACKAGE_luci-app-nfs=y. Same pattern as luci-app-dns-switch.
include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
