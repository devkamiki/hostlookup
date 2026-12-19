#!/usr/bin/env bash
# Build the unsigned release APK inside F-Droid's buildserver-trixie container
# so OpenJDK 21, Debian Trixie zlib, Rust 1.95.0, NDK r28c, paths, and
# SOURCE_DATE_EPOCH match F-Droid's reproducible builder.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"

if ! git -C "$root" diff --quiet || ! git -C "$root" diff --cached --quiet; then
  echo "working tree has uncommitted changes; commit before building a release APK" >&2
  exit 1
fi

commit_sha="$(git -C "$root" rev-parse HEAD)"
out_dir="$root/app/build/outputs/apk/release"
mkdir -p "$out_dir"
host_uid="$(id -u)"
host_gid="$(id -g)"

docker run --rm \
  -e COMMIT_SHA="$commit_sha" \
  -e HOST_UID="$host_uid" \
  -e HOST_GID="$host_gid" \
  -v "$root:/workspace:ro" \
  -v "$out_dir:/out" \
  registry.gitlab.com/fdroid/fdroidserver:buildserver-trixie \
  bash -euxo pipefail -c '
    export DEBIAN_FRONTEND=noninteractive
    source /etc/profile.d/bsenv.sh || true
    export ANDROID_HOME=/opt/android-sdk

    apt-get update
    apt-get -y dist-upgrade
    apt-get install -y sudo openjdk-21-jdk-headless gcc libc-dev rustup git python3
    update-alternatives --set java /usr/lib/jvm/java-21-openjdk-amd64/bin/java

    sdkmanager "platform-tools" "build-tools;31.0.0" "ndk;28.2.13676358"
    if [[ -d /home/vagrant/gradlew-fdroid/.git ]]; then
      git -C /home/vagrant/gradlew-fdroid pull --ff-only || true
    fi

    rm -rf /home/vagrant/build
    mkdir -p /home/vagrant/build /home/vagrant/.android /home/vagrant/.gradle
    git config --global --add safe.directory "*"
    git clone /workspace /home/vagrant/build/de.obsp.hostlookup
    git -C /home/vagrant/build/de.obsp.hostlookup remote set-url origin https://github.com/devkamiki/hostlookup
    git -C /home/vagrant/build/de.obsp.hostlookup checkout -f "$COMMIT_SHA"
    git -C /home/vagrant/build/de.obsp.hostlookup clean -dffx

    git clone --quiet --depth 1 --branch v0.3.2 \
      https://gitlab.com/fdroid/reproducible-apk-tools.git \
      /home/vagrant/build/srclib/reproducible-apk-tools

    for prop in \
      /home/vagrant/build/de.obsp.hostlookup/local.properties \
      /home/vagrant/build/de.obsp.hostlookup/app/local.properties; do
      cat > "$prop" <<EOF
sdk.dir=/opt/android-sdk
sdk-location=/opt/android-sdk
ndk.dir=/opt/android-sdk/ndk/28.2.13676358
ndk-location=/opt/android-sdk/ndk/28.2.13676358
EOF
    done

    rm -f /home/vagrant/build/de.obsp.hostlookup/gradle/wrapper/gradle-wrapper.jar
    source_date_epoch="$(git -C /home/vagrant/build/de.obsp.hostlookup log -n 1 --pretty=%ct)"
    chown -R vagrant:vagrant /home/vagrant /opt/android-sdk

    sudo -u vagrant env -i \
      HOME=/home/vagrant \
      USER=vagrant \
      LOGNAME=vagrant \
      SHELL=/bin/bash \
      LANG=C.UTF-8 \
      LC_ALL=C.UTF-8 \
      TERM=dumb \
      GRADLE_USER_HOME=/home/vagrant/.gradle \
      ANDROID_HOME=/opt/android-sdk \
      ANDROID_SDK=/opt/android-sdk \
      ANDROID_SDK_ROOT=/opt/android-sdk \
      ANDROID_NDK=/opt/android-sdk/ndk/28.2.13676358 \
      NDK=/opt/android-sdk/ndk/28.2.13676358 \
      ANDROID_NDK_HOME=/opt/android-sdk/ndk/28.2.13676358 \
      SOURCE_DATE_EPOCH="$source_date_epoch" \
      PATH="/opt/android-sdk/ndk/28.2.13676358:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/android-sdk/tools:/opt/android-sdk/platform-tools" \
      bash -euxo pipefail -c "
        cd /home/vagrant/build/de.obsp.hostlookup/app
        rustup default 1.95.0
        rustup target add aarch64-linux-android x86_64-linux-android
        /usr/local/bin/gradlew-fdroid assembleRelease
      "

    unsigned="/home/vagrant/build/de.obsp.hostlookup/app/build/outputs/apk/release/app-release-unsigned.apk"
    cp "$unsigned" /out/app-release-unsigned.apk
    python3 /home/vagrant/build/srclib/reproducible-apk-tools/zipalign.py \
      --page-size 16 --pad-like-apksigner --replace \
      "$unsigned" /out/app-release-fdroid-aligned.apk
    chown "$HOST_UID:$HOST_GID" /out/app-release-unsigned.apk /out/app-release-fdroid-aligned.apk
  '
