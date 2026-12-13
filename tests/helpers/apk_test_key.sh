# Sourced by every suite that builds APKs: gives krc a signing key of its own, under the directory named by $1.
# Without this, `krc --emit=apk` would use -- or make -- the key of the person running the tests, and on a CI machine it
# would refuse. The key is fixed, so the APKs are the same on every run. It protects nothing.
kr_apk_test_key() {
    mkdir -p "$1/kernrift" || return 1
    printf '%s\n' 00000000000000000000000000000000000000000000000000000000deadbeef > "$1/kernrift/apk-signing.key"
    chmod 600 "$1/kernrift/apk-signing.key"
    export XDG_CONFIG_HOME="$1"
}
