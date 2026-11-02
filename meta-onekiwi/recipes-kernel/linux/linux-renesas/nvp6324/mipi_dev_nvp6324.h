/* SPDX-License-Identifier: GPL-2.0 */
/*
 * Included by the vendor jaguar1_common.h. Declares the I2C accessors
 * implemented in nvp6324_drv.c (gpio_i2c_read/write map to these).
 */
#ifndef __NVP6324_MIPI_DEV_H__
#define __NVP6324_MIPI_DEV_H__

#include <linux/types.h>

u32 nvp6324_i2c_write(u8 da, u8 reg, u8 val);
u32 nvp6324_i2c_read(u8 da, u8 reg);

#endif
