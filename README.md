# New Relic PHP Agent — ZTS (Thread-Safe) Build

> **Unofficial community fork** — Compile the New Relic PHP agent with ZTS support so you can use it with [FrankenPHP](https://frankenphp.dev/), [parallel](https://www.php.net/manual/en/book.parallel.php), and other thread-safe PHP runtimes.

---

## Why does this exist?

The official [New Relic PHP agent](https://github.com/newrelic/newrelic-php-agent) **dropped ZTS support** in [v10.5](https://docs.newrelic.com/docs/release-notes/agent-release-notes/php-release-notes/php-agent-10-5-0-317/) and has not re-added it. That means you **cannot** use the agent with:

- **FrankenPHP** — now part of the [PHP Foundation](https://thephp.foundation/blog/2025/06/08/php-30/), default runtime for [Laravel](https://laravel.com/) and [Symfony](https://symfony.com/doc/current/setup/docker.html) Docker setups
- **ext-parallel** — PHP's native threading extension
- Any custom PHP build compiled with `--enable-zts`

Dozens of teams are blocked by this ([issue #864](https://github.com/newrelic/newrelic-php-agent/issues/864), open since March 2024). New Relic has said official support is coming, but there is no release date yet.

**This fork lets you build a working ZTS agent today**, so you don't have to choose between FrankenPHP and New Relic.

---

## Disclaimer

> **This is NOT an official New Relic product.** It is not supported, endorsed, or maintained by New Relic Inc.

- When New Relic ships official ZTS support, **switch to the official release**.
- This build is used in production by the maintainer, but **your mileage may vary**.
- The patches touch thread safety for global state, daemon connections, and signal handling. **Review the changes** before deploying to production.
- This fork does **not** guarantee compatibility with every New Relic feature (e.g. Infinite Tracing, Code-Level Metrics edge cases).

---

## Quick start

You only need **Docker** installed. The entire build happens inside a container.

### 1. Clone this repository

```bash
git clone https://github.com/theophileds/newrelic-php-agent-zts.git
cd newrelic-php-agent-zts
```

### 2. Build the agent

```bash
docker build -f Dockerfile.zts-build -t newrelic-php-zts .
```

This compiles both the PHP extension (`newrelic.so`) and the daemon binary. It takes **5–15 minutes** depending on your machine.

### 3. Extract the built files

```bash
docker create --name nr-extract newrelic-php-zts
docker cp nr-extract:/tmp/newrelic.so .     # not present — see note below
docker cp nr-extract:/usr/local/bin/newrelic-daemon .
docker rm nr-extract
```

> **Note:** The built image already installs `newrelic.so` into the correct extension
> directory via `php-config --extension-dir`. If you just want the raw `.so` to use
> in your own image, extract it from the builder stage instead:
> ```bash
> docker build -f Dockerfile.zts-build --target builder -t nr-builder .
> docker create --name nr-extract nr-builder
> docker cp nr-extract:/usr/src/newrelic-php-agent/agent/modules/newrelic.so .
> docker cp nr-extract:/usr/src/newrelic-php-agent/bin/daemon ./newrelic-daemon
> docker rm nr-extract
> ```

You now have two files in your current directory:
- `newrelic.so` — the PHP extension
- `newrelic-daemon` — the background daemon that sends data to New Relic

### 4. Add to your FrankenPHP Dockerfile

```dockerfile
FROM dunglas/frankenphp:latest-php8.3

# Copy the files you built in step 3
COPY newrelic.so /tmp/newrelic.so
COPY newrelic-daemon /usr/local/bin/newrelic-daemon

# Install the extension into the correct directory for this PHP version
RUN cp /tmp/newrelic.so "$(php-config --extension-dir)/newrelic.so" \
    && rm /tmp/newrelic.so

# Configure the agent (adjust app name and license key)
RUN echo "extension=newrelic.so"                              >  /usr/local/etc/php/conf.d/newrelic.ini \
    && echo "newrelic.enabled=true"                           >> /usr/local/etc/php/conf.d/newrelic.ini \
    && echo 'newrelic.appname="My App"'                       >> /usr/local/etc/php/conf.d/newrelic.ini \
    && echo "newrelic.license=${NEW_RELIC_LICENSE_KEY}"        >> /usr/local/etc/php/conf.d/newrelic.ini \
    && echo "newrelic.daemon.address=/tmp/.newrelic.sock"      >> /usr/local/etc/php/conf.d/newrelic.ini
```

### 5. Verify it works

```bash
docker run --rm your-image php -m | grep newrelic
# Should print: newrelic
```

---

## Using a different PHP version

The default build uses `dunglas/frankenphp:latest-php8.3`. To target a different version, pass the `PHP_IMAGE` build arg:

```bash
# PHP 8.4
docker build -f Dockerfile.zts-build \
    --build-arg PHP_IMAGE=dunglas/frankenphp:latest-php8.4 \
    -t newrelic-php-zts .
```

> The Dockerfile uses `php-config --extension-dir` so it works automatically regardless of PHP version.

---

## One-step build script (with optional S3 upload)

For CI/CD or team workflows, a convenience script is included:

```bash
# Build only — outputs a tarball in build/zts-artifacts/
./scripts/build-zts-agent.sh

# Build + upload to S3 with a presigned download URL
S3_BUCKET=my-artifacts-bucket ./scripts/build-zts-agent.sh --upload

# Show help
./scripts/build-zts-agent.sh --help
```

| Variable | Default | Description |
|----------|---------|-------------|
| `S3_BUCKET` | *(required for `--upload`)* | Your S3 bucket name |
| `AWS_REGION` | `eu-west-1` | AWS region |
| `PRESIGN_EXPIRY` | `604800` (7 days) | How long the download link stays valid |

---

## What was changed from the official agent

All changes are focused on making the agent thread-safe. Nothing was removed — the agent still works identically in NTS (non-thread-safe) mode.

| Area | What changed | Why |
|------|-------------|-----|
| **Transient wraprecs** | Moved from a static variable to per-request globals (TSRM) | Each thread needs its own list |
| **Wraprec hashmap** | Added mutex around the shared function/scope hashmaps | Concurrent read/write from threads |
| **Daemon connection** | Kept open across threads (no fork in ZTS); added stale FD check | ZTS uses threads, not forks |
| **Signal handlers** | Skipped in ZTS mode | Signal delivery to threads is unpredictable |
| **AWS ARN regex** | Compiled once during late init instead of on first use | Avoids race condition |
| **Static counters** | Made `_Atomic` | Shared across threads |
| **TSRM macros** | Added `ZEND_TSRMLS_CACHE_DEFINE/EXTERN/UPDATE` | Required by PHP for thread-local globals |
| **Install script** | Removed ZTS rejection check | Was blocking ZTS installs entirely |

---

## Building the standard (NTS) agent from source

A Dockerfile for non-ZTS builds is also included, in case you need to compile the standard agent from source:

```bash
docker build -f Dockerfile.nts-build -t newrelic-php-nts .
```

Most users don't need this — the [official New Relic packages](https://docs.newrelic.com/docs/agents/php-agent/installation/php-agent-installation-overview) already provide NTS builds.

---

## Keeping up with upstream

```bash
git remote add upstream https://github.com/newrelic/newrelic-php-agent.git
git fetch upstream
git merge upstream/main
# Resolve any conflicts in the patched files, then rebuild.
```

---

## Related links

- [Issue #864 — ZTS / FrankenPHP support request](https://github.com/newrelic/newrelic-php-agent/issues/864)
- [Official New Relic PHP agent](https://github.com/newrelic/newrelic-php-agent)
- [FrankenPHP](https://frankenphp.dev/)
- [New Relic PHP agent documentation](https://docs.newrelic.com/docs/agents/php-agent/getting-started/introduction-new-relic-php)

## License

Same as the upstream project: [Apache 2.0](https://apache.org/licenses/LICENSE-2.0.txt).
