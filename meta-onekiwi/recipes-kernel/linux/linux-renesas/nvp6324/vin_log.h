/* SPDX-License-Identifier: GPL-2.0 */
/* Allwinner vin_log.h replacement for the Nextchip vendor files */
#ifndef __NVP6324_VIN_LOG_H__
#define __NVP6324_VIN_LOG_H__

#include <linux/printk.h>

#define vin_log(fmt, ...)	pr_debug("nvp6324: " fmt, ##__VA_ARGS__)
#define vin_err(fmt, ...)	pr_err("nvp6324: " fmt, ##__VA_ARGS__)
#define vin_print(fmt, ...)	pr_info("nvp6324: " fmt, ##__VA_ARGS__)

#endif
