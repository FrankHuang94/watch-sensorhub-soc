# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# The firmware tests every routed chip must pass, driven through its pads. Sourced from the repository
# root by scripts/sim_routed.sh (IHP) and gf180/sim_gate.sh.
# name | program | extra testbench options. Flash cases start with the strap pin high.
FL="+flash_boot +flash=../build/flash"
table() { cat <<TXT
helloworld|helloworld|
test_wsh_reset|test/test_wsh_reset|
test_wsh_periph|test/test_wsh_periph|
test_wsh_se|test/test_wsh_se|
test_wsh_vad|test/test_wsh_vad|
test_wsh_sleep|test/test_wsh_sleep|
test_wsh_wdt|test/test_wsh_wdt|+wdt_bite
test_clint|test/test_clint|
test_compute|test/test_compute|
test_gpio|test/test_gpio|+gpio_loopback
test_interrupts|test/test_interrupts|
test_obi_timer|test/test_obi_timer|
test_soc_ctrl|test/test_soc_ctrl|
test_uart|test/test_uart|
flash_boot|test/test_wsh_reset|$FL/test_wsh_reset.hex
flash_wdt|test/test_wsh_wdt|$FL/test_wsh_wdt.hex +flash_asleep +wdt_bite
flash_empty|test/test_wsh_reset|+flash_boot +expect_boot_error=2
flash_corrupt|test/test_wsh_reset|$FL/test_wsh_reset.hex +flash_flip=500 +expect_boot_error=5
TXT
}
mkdir -p build/flash
for p in test_wsh_wdt test_wsh_reset; do
  scripts/make_flash_image.py "sw/bin/test/$p.hex" -o "build/flash/$p" >/dev/null || exit 1
done
