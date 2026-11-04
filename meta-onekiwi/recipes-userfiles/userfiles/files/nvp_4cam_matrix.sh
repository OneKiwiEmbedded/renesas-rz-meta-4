#!/bin/sh
# Broken-line comparison for 4-camera multi-VC capture. The fault only shows
# while the camera phases line up, so the configs are run interleaved for R
# rounds of T seconds each (same phase conditions for every config).
# Configs: full bypass with AXILEN 6 (BSP) / 8 (manual standard) / 15,
#          image processing with AXILEN 6 / 8.
# Usage: sh nvp_4cam_matrix.sh [T=45] [R=2] > /home/root/matrix.log; cat /home/root/matrix.log
T=${1:-45}; R=${2:-2}
r=1
while [ $r -le $R ]; do
	for cfg in "6 Y" "8 Y" "15 Y" "6 N" "8 N"; do
		set -- $cfg
		echo "##### round $r: axilen=$1 full_bypass=$2"
		sh /home/root/nvp_4cam_check.sh $T 25 4 0 $1 $2 2>&1 | grep -E "buffers in|^Cam|FIFO|multi-VC"
	done
	r=$((r + 1))
done
