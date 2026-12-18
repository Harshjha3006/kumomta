#!/bin/bash
# Docker-friendly wrapper for build-rpm.sh
# This script sets all necessary environment variables before calling build-rpm.sh
set -e

# Generate version information without git
export TAG_NAME="${TAG_NAME:-$(date +%Y.%m.%d)}"
export KUMO_RPM_VERSION="${KUMO_RPM_VERSION:-$(date +%Y.%m.%d.%H%M%S)_docker}"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(date +%s)}"
export RPM_NAME="${RPM_NAME:-kumomta-dev}"

echo "Building RPM with:"
echo "  TAG_NAME=$TAG_NAME"
echo "  KUMO_RPM_VERSION=$KUMO_RPM_VERSION"
echo "  RPM_NAME=$RPM_NAME"

HERE=$(pwd)
distroid=$(sh -c "source /etc/os-release && echo \$ID" | tr - _)
distver=$(sh -c "source /etc/os-release && echo \$VERSION_ID" | tr - _)

[[ ${RPM_NAME} == "kumomta-dev" ]] && export KEEP_DEBUG=yes
if [ ${KEEP_DEBUG} == "yes" ] ; then
  KEEP_DEBUG_SPEC=$(cat <<'EOT'
%global debug_package %{nil}
# Disable stripping
%global __strip /bin/true
%global __objdump /bin/true

# Tone down the compression level.
# It takes too long with the defaults on rocky9
# https://stackoverflow.com/a/10255406/149111
%define _source_payload w6.gzdio
%define _binary_payload w6.gzdio
# uncompressed is 1.3GB
# gzip 9 gives 370M in 2mins
# gzip 6       372M in 40s
# gzip 4       385M in 25s
# default      267M in 4mins
EOT
)
fi

CONFLICTS=kumomta
[[ ${RPM_NAME} == "kumomta" ]] && CONFLICTS=kumomta-dev

spec=$(mktemp)
trap "rm ${spec}" "EXIT"

cat > $spec <<EOF
Name: ${RPM_NAME}
Conflicts: ${CONFLICTS}
Version: ${KUMO_RPM_VERSION}
Release: 1.${distroid}${distver}
Packager: Wez Furlong <wez@wezfurlong.org>
License: MIT
URL: https://kumomta.com
Summary: A high performance, modern MTA.
Requires(pre): shadow-utils

${KEEP_DEBUG_SPEC}

%description
A high performance, modern MTA.

%build
echo "Doing the build bit here"

%post

if [ ! -f "/opt/kumomta/etc/policy/init.lua" ] ; then
  # Create initial policy script
  cp /opt/kumomta/share/minimal-init.lua /opt/kumomta/etc/policy/init.lua
fi
if [ ! -f "/opt/kumomta/etc/policy/tsa_init.lua" ] ; then
  # Create initial policy script
  cp /opt/kumomta/share/minimal-tsa_init.lua /opt/kumomta/etc/policy/tsa_init.lua
fi

if [ \$1 -eq 1 ] && [ -x "/usr/lib/systemd/systemd-update-helper" ]; then
    # Initial installation
    /usr/lib/systemd/systemd-update-helper install-system-units kumomta.service kumo-tsa-daemon.service || :
fi

%preun

if [ \$1 -eq 0 ] && [ -x "/usr/lib/systemd/systemd-update-helper" ]; then
    # Package removal, not upgrade
    /usr/lib/systemd/systemd-update-helper remove-system-units kumomta.service kumo-tsa-daemon.service || :
fi

%postun

if [ \$1 -ge 1 ] && [ -x "/usr/lib/systemd/systemd-update-helper" ]; then
    # Package upgrade, not uninstall
    /usr/lib/systemd/systemd-update-helper mark-restart-system-units kumomta.service kumo-tsa-daemon.service || :
fi

%pre
getent group kumod >/dev/null || groupadd --system kumod
getent passwd kumod >/dev/null || \
    useradd --system -g kumod -d /var/spool/kumod -s /sbin/nologin \
    -c "Service account for kumomta" kumod

for dir in /opt/kumomta/etc /opt/kumomta/etc/policy ; do
  [ -d "\$dir" ] || install -d --mode 755 --owner kumod --group kumod \$dir
done

for dir in /var/spool/kumomta /var/log/kumomta /opt/kumomta/etc/dkim ; do
  [ -d "\$dir" ] || install -d --mode 2770 --owner kumod --group kumod \$dir
done

exit 0

%install
set -x
cd ${HERE}
./assets/install.sh %{buildroot}/opt/kumomta
mkdir -p %{buildroot}/usr/lib/systemd/system
install -Dm644 ./assets/kumomta.service -t %{buildroot}/usr/lib/systemd/system
install -Dm644 ./assets/kumo-tsa-daemon.service -t %{buildroot}/usr/lib/systemd/system

%files
/opt/kumomta/sbin/kcli
/opt/kumomta/sbin/kumod
/opt/kumomta/sbin/proxy-server
/opt/kumomta/sbin/resolve-site-name
/opt/kumomta/sbin/resolve-queue-config
/opt/kumomta/sbin/resolve-shaping-domain
/opt/kumomta/sbin/tailer
/opt/kumomta/sbin/tls-probe
/opt/kumomta/sbin/toml2jsonc
/opt/kumomta/sbin/traffic-gen
/opt/kumomta/sbin/tsa-daemon
/opt/kumomta/sbin/validate-shaping
/opt/kumomta/sbin/accounting.sh
/opt/kumomta/sbin/explain-throttle
/opt/kumomta/share/bounce_classifier/*.toml
/opt/kumomta/share/minimal-init.lua
/opt/kumomta/share/minimal-tsa_init.lua
/opt/kumomta/share/policy-extras/*.lua
/opt/kumomta/share/policy-extras/*.toml
/opt/kumomta/share/community/*.toml
/usr/lib/systemd/system/kumomta.service
/usr/lib/systemd/system/kumo-tsa-daemon.service
EOF

/usr/bin/rpmbuild -bb $spec --verbose

echo "RPM build complete!"
ls -lh /root/rpmbuild/RPMS/*/*.rpm
