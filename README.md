# QNAP NTP Fix Script

## Summary

This script is designed to run on QNAP NAS devices to override their unreliable and inconsistent native time synchronization behavior. It stops all built-in time sync mechanisms, neutralizes crontab hacks, and sets up a clean `ntpd` daemon using your own configuration.

---

## Why?

QNAP's native time synchronization implementation is notoriously problematic:

- It frequently relies on `ntpdate` or custom scripts like `adjust_time` that can conflict with each other.
- Time sync is often configured redundantly in both cron jobs and services.
- Hardware clock sync behavior is chaotic, leading to inconsistent system times, especially after reboots.

This script **disables the mockery** from QNAP’s crontab and re-establishes a clean, reliable time sync routine based on an `ntpd` service using your own `ntp.conf` file.

---

## What it Does

- Disables QNAP-generated cron jobs that run `hwclock`, `ntpdate`, or `adjust_time` (see note below).
- Stops all time-related daemons (`ntpdated`, `ntpd`) and kills any leftover processes.
- Sets the system clock from the hardware clock.
- Syncs the system time with your own NTP server, retrying for about a minute in case the network is not up yet.
- Updates the hardware clock from the system clock.
- Restarts cron and launches a proper `ntpd` daemon using your own configuration file.

> **Note on cron jobs:** any uncommented crontab line that runs a program named `hwclock`, `ntpdate`, or `adjust_time` (bare or with a path, e.g. `/sbin/hwclock`) is commented out — including your own jobs, not just QNAP's. Lines that merely contain those words as part of a longer name (e.g. `my_ntpdate_wrapper.sh`) are left alone.

---

## Requirements

- One or more working NTP servers (e.g., on your LAN) set in the `NTP_SERVERS` list. The initial sync tries them in turn, starting from a random one
- The hardware clock mode in `HWCLOCK_MODE`: `-l` if it keeps local time, `-u` if it keeps UTC
- A valid `ntp.conf` file stored under path: such as `/share/YOURCUSTOMPATH/ntp.conf` that is set in the `$NTP_CONF_SRC` variable
- Admin/Root access on your QNAP device
- Familiarity with `autorun.sh` functionality

---

## How to Use

### 1. Install the Script in autorun
This script is intended to run automatically at boot using QNAP’s **autorun.sh** mechanism.

> ℹ️ This script is aimed at advanced users. It assumes you already know how to install and configure `autorun.sh` on your QNAP device.

If the network is not up when the script runs, it waits and retries the initial sync, which can take about a minute. To avoid delaying boot, start it in the background from `autorun.sh`, for example:

```bash
/share/YOURCUSTOMPATH/fix-ntp.sh >> /share/YOURCUSTOMPATH/fix-ntp.log 2>&1 &
```

### 2. Adjust QTS Settings

Inside QTS (the QNAP admin interface):

- Go to **Control Panel > Date and Time**
- Set time sync to **manual**
- Make sure **NTP Server application is disabled**

This ensures QTS won't interfere with the time settings after the script runs.

### 3. Run the script
Before rebooting execute the script and check whether it's working. Some `ntp.conf` files cause `ntpd` to crash so check the output of `ntpq -pw`. If all goes well and `ntpd` does not die after a few minutes, you might want to try rebooting your QNAP to test whether it is properly executed at boot time. 

---

## Credits

Created by a frustrated QNAP user who needed time to actually make sense.

---

## Disclaimer

Use at your own risk. This script directly modifies cron jobs and system services. Make sure you understand what it does before using it.
