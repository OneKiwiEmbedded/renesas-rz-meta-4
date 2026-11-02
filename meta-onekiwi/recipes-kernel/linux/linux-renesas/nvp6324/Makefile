# SPDX-License-Identifier: GPL-2.0
# Vendor Nextchip code is kept as-is; silence its warnings only.
ccflags-y += -Wno-switch-unreachable -Wno-implicit-fallthrough -Wno-comment \
	     -Wno-unused-function -Wno-unused-variable -Wno-unused-but-set-variable \
	     -Wno-missing-prototypes -Wno-missing-declarations

obj-y += nvp6324.o
nvp6324-objs := nvp6324_drv.o jaguar1_video.o jaguar1_video_eq.o jaguar1_coax_protocol.o
