#
# Copyright (C) 2016-2026 OpenWrt.org
#
# This is free software, licensed under the Apache License, Version 2.0 .
#

include $(TOPDIR)/rules.mk

LUCI_TITLE:=LuCI support for NFSv4 (kernel server exports + client mounts)
LUCI_DEPENDS:=+luci-compat +nfs-utils-v4 +nfs-kernel-server-v4 +mount-utils
LUCI_PKGARCH:=all
PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=2286927

include ../../luci.mk

# call BuildPackage - OpenWrt buildroot signature
