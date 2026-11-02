#!/bin/sh
# READ-ONLY check of the MIPI/CSI power and clocks on the SOM:
#  - PMIC RAA215300 registers (Buck3 = 1.8 V "Camera/MIPI" rail per the
#    HA0/HA2 report), compared with the RZ/V2H (#HA2) profile
#  - CSI/CRU clocks from debugfs
# Nothing is written to the PMIC (i2cget / i2cdetect -r only).

BUS=8

echo "=== I2C bus $BUS devices (read probe)"
i2cdetect -y -r $BUS

PMIC=""
for a in 0x12 0x6a; do
	v=$(i2cget -f -y $BUS $a 0x20 2>/dev/null) && { PMIC=$a; break; }
done
[ -n "$PMIC" ] || { echo "PMIC not answering at 0x12/0x6a on bus $BUS"; }

if [ -n "$PMIC" ]; then
	echo "=== PMIC at $PMIC  (reg: read / expected #HA2 / meaning)"
	chk() {
		v=$(i2cget -f -y $BUS $PMIC $1 2>/dev/null)
		printf "  %s: %-6s exp %-6s %s\n" $1 "$v" $2 "$3"
	}
	chk 0x20 0x05 "Buck1 enable"
	chk 0x21 0x02 "Buck1 active 0.9V (HA0=0x0A 1.1V)"
	chk 0x27 0x07 "Buck2 enable"
	chk 0x28 0x0e "Buck2 active 1.8V (HA0=0x08 1.2V)"
	chk 0x2e 0x05 "Buck3 enable   (1.8V Camera/MIPI)"
	chk 0x30 0x00 "Buck3 active 1.8V"
	chk 0x31 0x0f "Buck3 power-on delay (HA0=0x02)"
	chk 0x35 0x07 "Buck4 enable (3.3V)"
	chk 0x3c 0x07 "Buck5 enable (1.2V)"
	chk 0x8b 0x2e "MPIO1 = VR EN output (HA0=0x05)"
	chk 0x8c 0x2e "MPIO2 = VR EN output (HA0=0x09)"
	chk 0x8d 0x22 "MPIO3 = VR PGOOD in (HA0=0x00)"
	echo "=== PMIC raw dump 0x1E..0x90"
	i2cdump -f -y -r 0x1e-0x90 $BUS $PMIC b 2>/dev/null
fi

echo "=== CSI/CRU clocks"
mount -t debugfs none /sys/kernel/debug 2>/dev/null
grep -i -E "csi|cru|mipi|dphy" /sys/kernel/debug/clk/clk_summary 2>/dev/null || \
	echo "no clk_summary (debugfs not available)"
echo "=== regulators"
cat /sys/kernel/debug/regulator/regulator_summary 2>/dev/null | head -40
