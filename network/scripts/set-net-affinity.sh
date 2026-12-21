#!/bin/sh
# Move NIC IRQs from A55 (vendor default) to A76 cores:
#   eth2 (WAN, PPPoE) -> cpu4
#   eth1 (LAN)        -> cpu5
#   eth0 (LAN)        -> cpu6
# RPS spreads softirq processing across all four A76 cores.

set_irq() {
  mask="$1"; dev="$2"
  for irq in $(awk -v d="$dev" '$NF==d || $NF ~ "^"d"-" {gsub(":","",$1); print $1}' /proc/interrupts); do
    echo "$mask" > /proc/irq/$irq/smp_affinity 2>/dev/null
  done
}

set_irq 10 eth2
set_irq 20 eth1
set_irq 40 eth0

for i in eth0 eth1 eth2; do
  for q in /sys/class/net/$i/queues/rx-*; do
    [ -d "$q" ] && echo f0 > "$q/rps_cpus" 2>/dev/null
  done
done
