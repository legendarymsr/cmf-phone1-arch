# fork/battery/ — accurate battery percentage on mainline 7.3

On kernel 6.1 the vendor GM3.0 gauge reports the battery accurately. On mainline 7.3,
`mt6375-gauge` starts from one voltage/current sample taken while booting. A boot current
spike, corrected with the battery's 135 mOhm internal resistance, lifts that estimate, so
7.3 reads high (for example 38 % when 6.1 shows 25 %). The MT6375 coulomb counter (CAR,
sysfs `charge_counter`) keeps counting across reboots, but the driver did not keep its
charge across reboots.

Everything stays in `fork/`; `mainline/` is not edited.

## Files

- `mt6375-gauge-anchor.patch` — applied by `tetris-kernel build-7.3` to the kernel tree
  after `mainline/` has been copied in. It is skipped when it is already applied, and the
  build stops if it does not apply.
  - `charge_now` and `charge_full` of `/sys/class/power_supply/mt6375-battery` become
    writable. Writing `charge_now` anchors the remaining charge (and re-reads the coulomb
    counter so the next poll counts from that moment). Writing `charge_full` restores a
    learnt capacity, only within 70..110 % of the design capacity.
  - The boot estimate averages 5 voltage/current readings 20 ms apart and limits the
    internal-resistance correction to 60 mV, so one boot spike cannot add 150-270 mV.
- `tetris-battery-state.sh save|restore` — installed to
  `/usr/local/lib/tetris-battery/`.
  - `save` works on 6.1 (`battery`) and 7.3 (`mt6375-battery`). It writes kernel,
    timestamp, capacity, charge_full, charge_full_design, charge_now and charge_counter
    (when present) to `/var/lib/tetris-battery/state` via a temp file and rename.
  - `restore` runs at boot. On 6.1 it does nothing. On 7.3 it waits for
    `mt6375-battery/charge_now` (the gauge is a module).
    - Saved on 7.3, at most 24 h old, and both coulomb counter values present:
      `charge_now = saved_charge_now + (current_car - saved_car)`. If the counter moved by
      more than the full capacity it was probably reset, and the estimate is kept. The
      result is clamped to 0..full. A saved `charge_full` within 70..110 % is restored too.
    - Saved on 6.1, at most 30 min old: 7.3 starts from 6.1's `charge_now`, or from
      `capacity * full / 100`, so switching 6.1 -> 7.3 keeps 6.1's calibrated percentage.
    - Missing, stale or invalid state: the improved boot estimate is left as it is.
- `systemd/tetris-battery-state.service` — restores at boot, saves at shutdown.
- `systemd/tetris-battery-save.service` + `.timer` — saves every 5 minutes, so a sudden
  power loss or hard reboot still has a recent anchor.
- `install.sh` — installs the script and units, enables them, and saves the current state.
- `tests/run-tests.sh` — save/restore against mock `/sys/class/power_supply` trees.

## Install

```sh
cd ~/cmf-phone1-arch && git pull
sudo bash fork/battery/install.sh
sudo bash fork/kernel-switch/tetris-kernel.sh install
sudo tetris-kernel build-7.3
```

Check after booting 7.3:

```sh
journalctl -b -u tetris-battery-state --no-pager
cat /var/lib/tetris-battery/state
cat /sys/class/power_supply/mt6375-battery/{capacity,charge_now,charge_counter}
```
