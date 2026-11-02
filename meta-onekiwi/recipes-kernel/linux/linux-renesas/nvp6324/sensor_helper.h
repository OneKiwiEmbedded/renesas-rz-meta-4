/* SPDX-License-Identifier: GPL-2.0 */
/* Allwinner sensor_helper.h replacement for the Nextchip vendor files */
#ifndef __NVP6324_SENSOR_HELPER_H__
#define __NVP6324_SENSOR_HELPER_H__

#include <linux/printk.h>

#define sensor_dbg(fmt, ...)	pr_debug("nvp6324: " fmt, ##__VA_ARGS__)
#define sensor_err(fmt, ...)	pr_err("nvp6324: " fmt, ##__VA_ARGS__)
#define sensor_print(fmt, ...)	pr_info("nvp6324: " fmt, ##__VA_ARGS__)

#endif
