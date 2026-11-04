#!/usr/bin/env bash

audiobooks_prepare() {
    [[ "${AUDIOBOOKS_ENABLED:-no}" == yes ]] || return 0
    ensure_media_storage || return 1
    if ! id den-tts >/dev/null 2>&1; then
        useradd --system --user-group --home-dir /srv/den/audiobooks --shell /usr/sbin/nologin den-tts || return 1
    fi
    local group
    for group in render video; do
        if getent group "$group" >/dev/null; then usermod -a -G "$group" den-tts || return 1; fi
    done
    allow_data_traversal den-tts "$DATA_DIR" "$DATA_DIR/media" || return 1
    install -d -m 755 "$DATA_DIR/audiobooks" "$DATA_DIR/audiobooks/models" || return 1
    install -d -o den-tts -g den-tts -m 750 "$DATA_DIR/audiobooks/state" || return 1
    install -d -o den-tts -g den-tts -m 755 "$DATA_DIR/media/audiobooks" || return 1
    install -d -o den-tts -g den-tts -m 700 "$DATA_DIR/media/.audiobooks-work" || return 1
    install -d -o 33 -g den-tts -m 2770 "$DATA_DIR/media/ebook-inbox" || return 1
}

audiobooks_runtime() (
    umask 022
    local runtime=/opt/den-tts asset checksum candidate requirements
    if ! command -v ffmpeg >/dev/null; then
        if rpm -q ffmpeg-libs >/dev/null 2>&1; then
            dnf install -y ffmpeg || return 1
        else
            dnf install -y ffmpeg-free || return 1
        fi
    fi
    ffmpeg -hide_banner -encoders 2>/dev/null | grep -w libmp3lame >/dev/null ||
        fail 'FFmpeg lacks the libmp3lame encoder; install a compatible FFmpeg before audiobook setup.'
    requirements="$(cat "$DEPLOY_DIR/templates/audiobooks-requirements.txt" "$DEPLOY_DIR/templates/audiobooks-gpu-requirements.txt" | sha256sum | cut -d' ' -f1)" || return 1
    install -d -m 755 "$runtime" || return 1
    if [[ ! -f "$runtime/.requirements" || "$(cat "$runtime/.requirements")" != "$requirements" ]]; then
        dnf install -y python3.12 libsndfile portaudio || return 1
        python3.12 -m venv "$runtime/venv" || return 1
        "$runtime/venv/bin/pip" uninstall -y onnxruntime-gpu onnxruntime || return 1
        "$runtime/venv/bin/pip" install -r "$DEPLOY_DIR/templates/audiobooks-requirements.txt" || return 1
        if command -v nvidia-smi >/dev/null && nvidia-smi >/dev/null 2>&1; then
            "$runtime/venv/bin/pip" uninstall -y onnxruntime || return 1
            if ! "$runtime/venv/bin/pip" install -r "$DEPLOY_DIR/templates/audiobooks-gpu-requirements.txt"; then
                log 'WARNING: CUDA dependency installation failed; restoring the explicitly allowed CPU runtime.'
                "$runtime/venv/bin/pip" uninstall -y onnxruntime-gpu || return 1
                "$runtime/venv/bin/pip" install -r "$DEPLOY_DIR/templates/audiobooks-requirements.txt" || return 1
            fi
        fi
        printf '%s\n' "$requirements" > "$runtime/.requirements" || return 1
    fi
    for asset in kokoro-v1.0.onnx voices-v1.0.bin; do
        case "$asset" in
            kokoro-v1.0.onnx) checksum=7d5df8ecf7d4b1878015a32686053fd0eebe2bc377234608764cc0ef3636a6c5 ;;
            voices-v1.0.bin) checksum=d19762d46cf0e6648cb28a7711df1637aad15818185d13f4ff840d57f2f6dfed ;;
        esac
        if [[ -f "$DATA_DIR/audiobooks/models/$asset" ]] &&
            printf '%s  %s\n' "$checksum" "$DATA_DIR/audiobooks/models/$asset" | sha256sum --check --status; then
            continue
        fi
        candidate="$(mktemp)" || return 1
        if ! curl -fLsS --retry 3 "https://github.com/nazdridoy/kokoro-tts/releases/download/v1.0.0/$asset" -o "$candidate" ||
            ! printf '%s  %s\n' "$checksum" "$candidate" | sha256sum --check --status ||
            ! install -m 644 "$candidate" "$DATA_DIR/audiobooks/models/$asset"; then
            rm -f "$candidate"
            fail "Could not download and verify Kokoro asset: $asset"
        fi
        rm -f "$candidate"
    done
    install -m 644 "$DEPLOY_DIR/templates/audiobooks.py" "$runtime/audiobooks.py" || return 1
    install -m 755 "$DEPLOY_DIR/templates/audiobooks-run.sh" "$runtime/run" || return 1
    chmod -R a+rX "$runtime/venv"
)

audiobooks_environment() {
    local device="$1"
    install -d -m 755 /etc/den-plus || return 1
    {
        printf 'AUDIOBOOKS_VOICE=%s\nAUDIOBOOKS_LANG=%s\nAUDIOBOOKS_DEVICE=%s\nNVIDIA_GPU_ID=%s\n' \
            "$AUDIOBOOKS_VOICE" "$AUDIOBOOKS_LANG" "$device" "${NVIDIA_GPU_ID:-0}"
        printf 'HOME=/srv/den/audiobooks/state\n'
    } > /etc/den-plus/audiobooks.env || return 1
    chmod 644 /etc/den-plus/audiobooks.env
}

audiobooks_nextcloud() {
    local mounts existing
    core_compose exec -T -u www-data nextcloud php occ user:info "$AUDIOBOOKS_USER" >/dev/null || return 1
    core_compose exec -T -u www-data nextcloud php occ app:enable files_external || return 1
    mounts="$(core_compose exec -T -u www-data nextcloud php occ files_external:list --output=json)" || return 1
    existing="$(jq -r '.[] | select(.mount_point == "/Audiobook Inbox") | .mount_id' <<< "$mounts")" || return 1
    if [[ -n "$existing" ]]; then
        jq -e --arg user "$AUDIOBOOKS_USER" '
            [.[] | select(.mount_point == "/Audiobook Inbox")] |
            length == 1 and .[0].storage == "\\OC\\Files\\Storage\\Local" and
            .[0].configuration.datadir == "/mnt/audiobook-inbox" and
            .[0].applicable_users == [$user] and .[0].applicable_groups == []' <<< "$mounts" >/dev/null ||
            fail 'Existing Audiobook Inbox mount differs; review it before proceeding.'
    else
        existing="$(core_compose exec -T -u www-data nextcloud php occ files_external:create \
            'Audiobook Inbox' local null::null -c datadir=/mnt/audiobook-inbox \
            --applicable-user="$AUDIOBOOKS_USER" --output=json |
            jq -er 'if type == "number" then .
                elif type == "array" and length == 1 then .[0].mount_id
                else error("Unexpected Nextcloud mount response") end |
                if type == "number" and . > 0 then . else error("Invalid mount ID") end')" || return 1
    fi
    core_compose exec -T -u www-data nextcloud php occ files_external:verify "$existing"
}

audiobooks_setup() {
    [[ "${AUDIOBOOKS_ENABLED:-no}" == yes ]] || fail 'Set AUDIOBOOKS_ENABLED=yes in /srv/den/plus/deployment/.env first.'
    audiobooks_stop || return 1
    audiobooks_prepare || return 1
    audiobooks_runtime || return 1
    local probe status=0 device="$AUDIOBOOKS_DEVICE"
    probe="$(mktemp -d "$DATA_DIR/audiobooks/state/preview.XXXXXX")" || return 1
    chown den-tts:den-tts "$probe" || return 1
    printf 'Welcome to your DEN audiobook library. This is a short preview of your chosen narrator.\n' > "$probe/preview.txt" || return 1
    chmod 644 "$probe/preview.txt" || return 1
    runuser -u den-tts -- env NVIDIA_GPU_ID="${NVIDIA_GPU_ID:-0}" HOME="$DATA_DIR/audiobooks/state" \
        /opt/den-tts/run --convert "$probe/preview.txt" --destination "$probe" \
        --root "$DATA_DIR/audiobooks" --voice "$AUDIOBOOKS_VOICE" --lang "$AUDIOBOOKS_LANG" --device "$device" --probe || status=$?
    if [[ "$status" == 75 ]]; then fail 'GPU is busy. Audiobooks remain paused; rerun setup when it has sufficient free memory.'; fi
    if [[ "$status" != 0 ]]; then
        [[ "$device" == auto ]] || fail "Narration probe failed; inspect $probe and the error above."
        log 'WARNING: GPU generation could not be verified; testing explicitly allowed CPU fallback.'
        device=cpu
        runuser -u den-tts -- env HOME="$DATA_DIR/audiobooks/state" /opt/den-tts/run \
            --convert "$probe/preview.txt" --destination "$probe" --root "$DATA_DIR/audiobooks" \
            --voice "$AUDIOBOOKS_VOICE" --lang "$AUDIOBOOKS_LANG" --device cpu --probe || return 1
    fi
    device="$(jq -er '.device' "$probe/den-narration.json")" || return 1
    install -m 644 "$probe/0001-preview.mp3" "$DATA_DIR/media/audiobooks/voice-preview.mp3" || return 1
    audiobooks_environment "$device" || return 1
    install -m 644 "$DEPLOY_DIR/templates/systemd/den-audiobooks."{service,timer} /etc/systemd/system/ || return 1
    systemctl daemon-reload || return 1
    core_compose config --quiet || return 1
    core_compose up -d --no-deps --wait --wait-timeout 900 nextcloud nextcloud-cron || return 1
    audiobooks_nextcloud || return 1
    audiobooks_start || return 1
    rm -f "$probe/preview.txt" "$probe/0001-preview.mp3" "$probe/den-narration.json" "$probe/den-error.json" || return 1
    find "$probe" -maxdepth 1 -type f -name 'onnx-profile*.json' -delete || return 1
    rmdir "$probe" || return 1
    log "Audiobooks ready ($device). Upload EPUB/TXT/text-PDF to Nextcloud's Audiobook Inbox."
    log 'Add a Jellyfin Books library at /media/audiobooks. Voice preview: voice-preview.mp3.'
}

audiobooks_start() {
    [[ "${AUDIOBOOKS_ENABLED:-no}" == yes ]] || return 0
    [[ -f /etc/den-plus/audiobooks.env ]] || fail 'Audiobooks are enabled but not provisioned; run sudo den-plus audiobooks-setup.'
    systemctl enable --now den-audiobooks.timer
}

audiobooks_stop() {
    [[ -f /etc/systemd/system/den-audiobooks.timer ]] || return 0
    systemctl stop den-audiobooks.timer den-audiobooks.service
}

audiobooks_status() {
    [[ "${AUDIOBOOKS_ENABLED:-no}" == yes ]] || fail 'Audiobooks are not enabled; see docs/audiobooks.md.'
    systemctl status den-audiobooks.timer --no-pager || return 1
    systemctl show den-audiobooks.service -p ActiveState -p Result -p ExecMainStatus || return 1
    cat /etc/den-plus/audiobooks.env || return 1
    find "$DATA_DIR/audiobooks/state" -maxdepth 1 -name '*.json' -exec cat {} \; || return 1
    journalctl -u den-audiobooks.service -n 30 --no-pager
}

audiobooks_health_check() {
    [[ "${AUDIOBOOKS_ENABLED:-no}" == yes ]] || return 0
    systemctl is-active --quiet den-audiobooks.timer || fail 'Audiobook timer is down; run sudo den-plus audiobooks-status.'
    if systemctl is-failed --quiet den-audiobooks.service; then
        fail 'Audiobook worker failed; run sudo den-plus audiobooks-status.'
    fi
    [[ -d "$DATA_DIR/audiobooks/state" ]] || fail 'Audiobook state directory is missing; rerun setup.'
    local record status
    for record in "$DATA_DIR/audiobooks/state/"*.json; do
        [[ -e "$record" ]] || continue
        status="$(jq -er '.status' "$record")" || return 1
        case "$status" in
            done) ;;
            failed) fail 'Audiobook conversion failed; run sudo den-plus audiobooks-status.' ;;
            *) fail "Invalid audiobook state record: $record" ;;
        esac
    done
}
