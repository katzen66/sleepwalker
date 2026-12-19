# sleepwalker

A small POSIX shell script that periodically runs a check command and spins a host up or down based on the command's exit code.

## How it works

- Runs `CHECK_CMD` and reads its exit code.
- If the exit code equals `EXPECTED_CODE` (default `0`), the condition is **true**: the host is spun up (if not already up).
- If the exit code is anything else, the condition is **false**: the host is spun down immediately (on the first false check), unless sticky keep-up is active.
- If the exit code equals `STICKY_CODE` (optional), sticky keep-up mode is **toggled** (edge-triggered on the transition into that code, to avoid flapping).

## Requirements

- POSIX `sh`
- Commands/scripts for the condition check and for spinning the host up/down (provided by you)

## Configuration

Configuration is read from environment variables and/or a config file.

- `CONFIG_FILE` (env): path to a config file to source (default: `/etc/sleepwalker.conf`)

See [`sleepwaker.conf.sample`](./sleepwaker.conf.sample) for a full example.

### Examples

Custom script:

```sh
CHECK_CMD="/usr/local/bin/check-condition.sh"
EXPECTED_CODE="0"
```

HTTP check via `curl` (true when response code is 200):

```sh
CHECK_CMD='[ "$(curl -s -o /dev/null -w "%{http_code}" --max-time 10 https://example.internal/status)" = "200" ]'
EXPECTED_CODE="0"
```

Use `curl --fail` (true on HTTP 2xx; non-2xx/network errors become nonzero):

```sh
CHECK_CMD='curl --fail --silent --show-error --max-time 10 https://example.internal/status -o /dev/null'
EXPECTED_CODE="0"
```

### Variables

| Variable | Default | Description |
|---|---|---|
| `CHECK_CMD` | *(required)* | Command to run for the condition check; its exit code is used |
| `EXPECTED_CODE` | `0` | Exit code meaning "condition is true" |
| `STICKY_CODE` | *(empty/disabled)* | Exit code that flips sticky keep-up on/off |
| `SPIN_UP_CMD` | *(required)* | Command to spin the host up |
| `SPIN_DOWN_CMD` | *(required)* | Command to spin the host down |
| `HOST_UP_CHECK_CMD` | *(empty)* | Optional command; exit `0` means host is already up. If unset, local state is used |
| `CHECK_INTERVAL` | `60` | Seconds between checks in loop mode |
| `MODE` | `loop` | `loop` or `once` |
| `CONFIG_ID` | hash of `CONFIG_FILE` path | State namespace identifier |
| `STATE_DIR` | `/var/lib/sleepwalker/$CONFIG_ID` | Directory for state files |
| `STICKY_FILE` | `$STATE_DIR/keepup` | Sticky keep-up flag file |
| `CONFIG_FILE` | `/etc/sleepwalker.conf` | Config file to source |

## Usage

```sh
# Run continuously (uses MODE from config, default: loop)
CONFIG_FILE=./sleepwaker.conf.sample ./sleepwalker.sh run

# Run continuously with an explicit loop
CONFIG_FILE=./sleepwaker.conf.sample ./sleepwalker.sh loop

# Run a single check (useful for cron/systemd timers)
CONFIG_FILE=./sleepwaker.conf.sample ./sleepwalker.sh once
```

## Sticky keep-up toggle

Sticky keep-up prevents spin-down while enabled (the host is kept/forced up).

Manual control:

```sh
./sleepwalker.sh sticky on
./sleepwalker.sh sticky off
./sleepwalker.sh sticky toggle
./sleepwalker.sh sticky status
```

Automatic control:

- Set `STICKY_CODE` in config. When the check command returns that exit code, sticky mode flips on/off.
- The flip is edge-triggered (only when the code changes into `STICKY_CODE`), so repeated `STICKY_CODE` results do not keep toggling.

## State files

By default, state is namespaced per config file (using a `cksum` hash of the `CONFIG_FILE` path), so multiple configs do not collide:

- `$STATE_DIR/keepup` - sticky keep-up flag (when present, sticky is on)
- `$STATE_DIR/host.up` - local "host is up" marker (used when `HOST_UP_CHECK_CMD` is not set)
- `$STATE_DIR/last_code` - last seen exit code (used for edge-triggered sticky toggling)

You can override `CONFIG_ID`, `STATE_DIR`, or `STICKY_FILE` in the config/env.
