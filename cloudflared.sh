# Gerenciado por cloudflared-manager
description="Cloudflare Tunnel"
supervisor="supervise-daemon"
command="/usr/local/bin/cloudflared"
command_user="cfconnector:cfconnector"
command_args="tunnel --config /etc/cloudflared/config.yml --no-autoupdate --metrics 127.0.0.1:49312 run --token-file /etc/cloudflared/token"
respawn_delay=5
respawn_max=0
retry="TERM/35/KILL/5"
depend() {
    need net
    after firewall
}
OPENRC
    chmod 755 "$svc"
    cp "$0" "$tmp/manager"
    chmod 755 "$tmp/manager"
    mv -f "$tmp/manager" "$manager"
fi
if [[ -f $tmp/new ]]; then
    if [[ -x $bin ]]; then cp -p "$bin" "$tmp/previous"; fi
    mv -f "$tmp/new" "$bin"
fi
if [[ $mode == install ]]; then
    rc-update add cloudflared default
    rc-update add "$cron" default
    rc-service "$cron" start 9>&-
    if ! crontab -l > "$tmp/old" 2>"$tmp/err"; then
        grep -Eqi 'no crontab|no such file' "$tmp/err" || { cat "$tmp/err" >&2; die "Erro ao ler crontab."; }
        : > "$tmp/old"
    fi
    awk '!/ # cf-manager-(update|restart)$/' "$tmp/old" > "$tmp/cron"
    cat >> "$tmp/cron" <<'CRON'
17 3 * * * /usr/local/sbin/cloudflared-manager update 2>&1 | PATH=/usr/bin:/bin:/usr/sbin:/sbin logger -t cf-update # cf-manager-update
0 * * * * /usr/local/sbin/cloudflared-manager restart 2>&1 | PATH=/usr/bin:/bin:/usr/sbin:/sbin logger -t cf-restart # cf-manager-restart
CRON
    crontab "$tmp/cron"
fi
if restart_cf; then
    echo "cloudflared $tag conectado."
elif [[ -f $tmp/previous ]]; then
    echo "Falha após atualização. Restaurando o binário anterior." >&2
    mv -f "$tmp/previous" "$bin"
    restart_cf || die "Versão anterior restaurada, mas sem conexão. Verifique rede e token."
    die "Atualização revertida. Versão anterior conectada."
else
    die "Serviço sem conexão confirmada. Verifique token, rede e porta local 49312."
fi
