# Sourced by every suite that builds APKs: gives krc a signing key of its own, under the directory named by $1.
# Without this, `krc --emit=apk` would use -- or make -- the key of the person running the tests, and on a CI machine it
# would refuse. The key is fixed, so the APKs are the same on every run. It protects nothing.
kr_apk_test_key() {
    kr_apk_test_key_put "$1" || return 1
    export XDG_CONFIG_HOME="$1"
}

# kr_apk_test_key_put DIR: the same key at DIR/kernrift/apk-signing.key, and nothing exported: for builds that
# name their own XDG_CONFIG_HOME on the command line (the S2 block of run_tests.sh). With CI set, krc refuses to
# make a key, so such a config needs this one.
kr_apk_test_key_put() {
    mkdir -p "$1/kernrift" || return 1
    printf '%s\n' 00000000000000000000000000000000000000000000000000000000deadbeef > "$1/kernrift/apk-signing.key"
    chmod 600 "$1/kernrift/apk-signing.key"
}

# kr_apk_verify APK: apksigner's verdict on the signature, and APK_SIG for the
# text of the row. apksigner is taken from PATH, else from the newest
# build-tools of $ANDROID_HOME, $ANDROID_SDK_ROOT or ~/android-sdk; without one
# the status is 0 and the text says that the signature was not looked at.
kr_apk_verify() {
    _kav=$(command -v apksigner || true)
    for _kav_d in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "${HOME:-}/android-sdk"; do
        [ -z "$_kav" ] && [ -d "$_kav_d/build-tools" ] || continue
        while IFS= read -r _kav_t; do      # -V: 34.0.0 is newer than 9.0.0
            if [ -x "$_kav_t" ]; then _kav=$_kav_t; fi
        done <<< "$(printf '%s\n' "$_kav_d"/build-tools/*/apksigner | sort -V)"
    done
    APK_SIG="signature not checked: no apksigner"
    [ -n "$_kav" ] || return 0
    APK_SIG="signature verified by apksigner"
    "$_kav" verify "$1" > /dev/null 2>&1
}
