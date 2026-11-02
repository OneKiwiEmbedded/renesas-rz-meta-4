#!/bin/sh
# CSI-2 LINK status per RZ/V2H HW manual (R01UH1032EJ0140, 9.2.3.2) + CPG
# reset/clock monitors for CRU0, read WHILE streaming. Status bits are cleared
# through the *SC (status clear) registers first, then sampled after 1 s.
# Usage: sh nvp_csistatus.sh

B=0x16000000            # CRU0 base; LINK registers at +0x400
CPG=0x10420000
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $2; }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.5
echo 0 > /sys/module/nvp6324/parameters/channel
echo N > /sys/module/nvp6324/parameters/test_pattern
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY

v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > /tmp/nvp_st.log 2>&1 &
PID=$!
sleep 1.5

echo "=== CPG (CRU0)"
rm5=$(r $CPG+0xA14); ck6=$(r $CPG+0x818)
echo "CPG_RST_12    = $(r $CPG+0x930)"
echo "CPG_RSTMON_5  = $rm5  -> PRESETN=$(( ($rm5>>22)&1 )) ARESETN=$(( ($rm5>>23)&1 )) S_RESETN(D-PHY)=$(( ($rm5>>24)&1 ))  (1 = still IN RESET)"
echo "CPG_CLKMON_6  = $ck6  -> aclk=$(( ($ck6>>18)&1 )) vclk=$(( ($ck6>>19)&1 )) pclk=$(( ($ck6>>20)&1 ))  (1 = on)"

echo "=== LINK config"
echo "MCG=$(r $B+0x400) MCT0=$(r $B+0x410) MCT2=$(r $B+0x418) MCT3=$(r $B+0x41C) RTCT=$(r $B+0x428) RTST=$(r $B+0x42C) EPCT=$(r $B+0x440)"
echo "DTEL=$(r $B+0x460) DTEH=$(r $B+0x464) S_TIMCTL=$(r $B+0x81C) SWAPCTL=$(r $B+0x838) S_DPHYCTL_MSB=$(r $B+0x834)"

# clear latched status (write 1 to clear)
w $B+0x474 0xFFFFFFFF                                  # RXSC
for o in 0x484 0x494 0x4A4 0x4B4; do w $B+$o 0xFFFFFFFF; done   # DLSC0..3
w $B+0x504 0xFFFFFFFF                                  # VCSC0
w $B+0x604 0xFFFFFFFF                                  # PMSC
sleep 1

echo "=== LINK status after clear + 1 s"
echo "MIST  (0x450) = $(r $B+0x450)"
rx=$(r $B+0x470)
echo "RXST  (0x470) = $rx  -> RACTDET=$(( ($rx>>17)&1 )) RACT=$(( ($rx>>16)&1 )) FRM0=$(( $rx&1 ))   (RACTDET=1: a packet was received)"
i=0
for o in 0x480 0x490 0x4A0 0x4B0; do
	echo "DLST$i (${o}) = $(r $B+$o)   (ESH=SoT error, EES=escape error, ECT=control error)"
	i=$((i + 1))
done
echo "VCST0 (0x500) = $(r $B+0x500)"
pm=$(r $B+0x600)
echo "PMST  (0x600) = $pm  -> DLSS=$(( ($pm>>16)&15 )) CLSS=$(( ($pm>>14)&1 )) CSN=$(( ($pm>>3)&1 )) CSX=$(( ($pm>>2)&1 )) DSN=$(( ($pm>>1)&1 )) DSX=$(( $pm&1 ))"
echo "GSST  (0x684) = $(r $B+0x684)"
echo "CRU INTS1=$(r $B+0x0C) INTS2=$(r $B+0x10)"

kill $PID; sleep 0.3; kill -9 $PID 2>/dev/null
echo "frames: $(tr -cd '<' < /tmp/nvp_st.log | wc -c)"
