# meta-renesas-claude — NVP6324 (MY-CAM004M) cho OneKiwi RZ/V2H 4GB

Layer Yocto (Dunfell, kernel 5.10.145-cip17) cho module AHD 4 kênh Nextchip NVP6324.
Chi tiết quá trình tìm lỗi: `NVP/report-claude.md`.

## Trạng thái
- **1 camera 1080p25 → ảnh màu đúng (YUYV), 4 lane** (đã kiểm chứng trên board 4GB bằng script trước khi build).
- 4 camera cùng lúc: chưa làm.

## Các lỗi đã sửa
| Lỗi | Sửa ở đâu |
|---|---|
| CRU đặt mốc ngắt "ghi xong" `AMnIVTnADDR = buffer + sizeimage` (địa chỉ không bao giờ được ghi) → không bao giờ trả frame | `rzg2l-dma.c`: `+ sizeimage − 0x20` |
| 1242 Mbps: lane 2/3 lỗi ErrSotHS (skew giữa các lane); 979 Mbps lúc sạch lúc lỗi | NVP PLL `Bank21 0x40/0x41 = 0xDC/0x10` (PLL "720P" của vendor) → ~829 Mbps, cả 4 lane sạch |
| `DATA_OUT_MODE` (Bank0 `0x1C`) giữ giá trị cũ (màu nền) → U/V = 0x10 | ghi lại mỗi lần stream on |
| Thứ tự byte Y V Y U | `DATA_OUT_MODE = 3` (Cb/Cr change) → **YUYV** chuẩn |
| Dừng stream treo vĩnh viễn (`while(1)` chờ `VSRSTS`) | `rzg2l-csi2.c`: chờ link hết gói 1 frame (manual Fig. 9.2-65) + giới hạn số lần thử |
| Lớp phủ motion detection làm tối từng dải 120 px | tắt motion (Bank4 `0x00/07/0E/15 = 0x01`) |
| Bản cũ gỡ CRU full bypass (ATH) | dùng `rzg2l-dma.c` bản socmanhinh (ATH + dtype 0x1E) |

## Thành phần
- `rzg2l-dma.c`: bản socmanhinh + sửa IVT.
- `rzg2l-csi2.c`: gốc Renesas, RX deskew off, các param debug (`dphy_swap`, `hs_settle`, `data_lanes`, `timctl_low`; `lane_map` vô tác dụng — vùng Reserved).
- `nvp6324/nvp6324_drv.c`: driver mới + code Nextchip gốc (`jaguar1_video*.c`, `jaguar1_coax_protocol.c`).
- DTS 4GB: `link-frequencies = <414500000>`, tắt `csi22/23`.

## Param runtime `/sys/module/nvp6324/parameters/`
| Param | Mặc định | Ý nghĩa |
|---|---|---|
| `channel` | 0 | camera 0..3 ra VC0 (4 = cả 4, chưa hỗ trợ tách) |
| `data_out_mode` | 3 | 3 = YUYV, 0 = YVYU |
| `test_pattern` | N | NVP xuất màu nền |
| `cont_clk` | N | continuous clock |
| `mipi_lanes` | 4 | phải khớp `rzg2l_csi2 data_lanes` |
| `ahd_fps` | 25 | 25 / 30 |

## Build
`bblayers.conf` dùng `meta-renesas-claude`, rồi:
```bash
bitbake linux-renesas -c cleansstate && bitbake linux-renesas
```
Chép `Image` + `onekiwi-rzv2h-4gb.dtb` vào `/boot`, reboot.

## Test
```sh
sh /home/root/nvp_test.sh 0        # Cam1, 25 frame → /home/root/nvp_ch0.yuyv (103680000 byte)
gst-launch-1.0 v4l2src device=/dev/video0 ! video/x-raw,format=YUY2,width=1920,height=1080 ! videoconvert ! waylandsink
```
Đúng: `VCST0 = 0x03000040`, `DLST0..3 = 0`, `S_TIMCTL = 0x1200`, `MCT2 = 0x000A0005`, `IVT1 = MB1 + 0x3F47E0`, IRQ `cru0` tăng.
PC: `ffmpeg -f rawvideo -pix_fmt yuyv422 -s 1920x1080 -i nvp_ch0.yuyv -frames:v 1 ch0.png`
