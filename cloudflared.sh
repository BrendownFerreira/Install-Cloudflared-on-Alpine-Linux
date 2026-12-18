#!/bin/sh
# Alpine Linux com OpenRC. Pode ser iniciado por sh ou bash.
set -e
if [ -z "${BASH_VERSION:-}" ]; then
    if ! command -v bash >/dev/null; then
        [ "$(id -u)" = 0 ] && apk add --no-cache bash
    fi
    exec /bin/bash "$0" "$@"
fi
set +x
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
umask 077
die() { echo "Erro: $*" >&2; exit 1; }
(( EUID == 0 )) || die "Execute como root."
[[ -f /etc/alpine-release && -d /run/openrc ]] || die "Requer Alpine iniciado com OpenRC."
mode=${1:-install}
bin=/usr/local/bin/cloudflared
manager=/usr/local/sbin/cloudflared-manager
dir=/etc/cloudflared
svc=/etc/init.d/cloudflared
marker='# Gerenciado por cloudflared-manager'
case $mode in
    install) apk add --no-cache bash curl ca-certificates jq flock logrotate ;;
    update|restart|check|uninstall) ;;
    *) die "Uso: $0 [install|update|restart|check|uninstall]" ;;
esac
# Não transmitir o descritor da trava ao daemon.
exec 9>/run/cloudflared-manager.lock
flock -w 180 9 || die "Outra manutenção em andamento."
service_cf() { rc-service cloudflared "$@" 9>&-; }
ready() { curl -q -fs --noproxy '*' --max-time 2 http://127.0.0.1:49312/ready >/dev/null; }
wait_ready() {
    for ((i=0;i<45;i++)); do
        if ready && service_cf status >/dev/null 2>&1; then return 0; fi
        sleep 1
    done
    return 1
}
restart_cf() {
    service_cf restart || service_cf start || return 1
    wait_ready
}
if [[ $mode != install ]]; then
    grep -Fqx "$marker" "$svc" || die "Instale primeiro."
fi
if [[ $mode == restart ]]; then
    restart_cf || die "Sem conexão após reiniciar. Confira o serviço e o painel Cloudflare."
    exit 0
fi
if [[ $mode == check ]]; then
    # Serviço parado de propósito não é religado.
    service_cf status >/dev/null 2>&1 || exit 0
    for ((i=0;i<6;i++)); do ready && exit 0; sleep 10; done
    echo "Túnel sem conexão há 1 minuto. Reiniciando." >&2
    restart_cf || die "Sem conexão após reiniciar. Confira o serviço e o painel Cloudflare."
    exit 0
fi
if [[ $mode == uninstall ]]; then
    service_cf stop || true
    rc-update del cloudflared default 2>/dev/null || true
    if crontab -l > /run/cf-cron.old 2>/dev/null; then
        awk '!/ # cf-manager-[a-z]+$/' /run/cf-cron.old | crontab -
    fi
    rm -f /run/cf-cron.old
    rm -rf "$svc" "$bin" "$dir" /etc/logrotate.d/cloudflared /var/log/cloudflared
    deluser cfconnector 2>/dev/null || true
    delgroup cfconnector 2>/dev/null || true
    rm -f "$manager"
    echo "cloudflared removido."
    exit 0
fi
mkdir -p /usr/local/bin /usr/local/sbin
tmp=$(mktemp -d /usr/local/bin/.cf.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
if [[ $mode == install ]]; then
    if [[ -e $svc ]] && ! grep -Fqx "$marker" "$svc"; then
        die "Já existe um serviço cloudflared externo. Preserve a configuração e migre-o antes de instalar."
    fi
    if [[ ! -e $svc && ( -e $bin || -e $dir/config.yml || -e $dir/token || -e /etc/conf.d/cloudflared ) ]]; then
        die "Instalação preexistente detectada. Nenhum arquivo do túnel foi sobrescrito."
    fi
    cron=crond
    if [[ -x /etc/init.d/cronie ]] && { rc-service cronie status >/dev/null 2>&1 || [[ ! -x /etc/init.d/crond ]]; }; then
        cron=cronie
    fi
    [[ -x /etc/init.d/$cron ]] || die "Serviço do cron não encontrado."
    if [[ -t 0 ]]; then
        printf 'Cole o token completo do túnel (Enter mantém o existente): ' >&2
        IFS= read -rs secret || die "Falha ao ler token."
        echo >&2
    else
        # Token também pode vir pela entrada padrão, sem aparecer no histórico.
        IFS= read -r secret || true
    fi
    if [[ -n $secret ]]; then
        [[ $secret =~ ^[A-Za-z0-9_+/=-]{60,}$ ]] || die "Cole apenas o token, sem o comando ou UUID."
        printf '%s' "$secret" > "$tmp/token"
    elif [[ ! -s $dir/token ]]; then die "Token obrigatório na primeira instalação."
    fi
    unset secret
fi
case $(apk --print-arch) in
    x86_64) arch=amd64 ;;
    aarch64) arch=arm64 ;;
    *) die "Arquitetura não suportada. Use x86_64 ou aarch64." ;;
esac
asset=cloudflared-linux-$arch
fetch() { curl -q -fsSL --proto '=https' --retry 2 --retry-max-time 120 --connect-timeout 12 --max-time 90 "$1" -o "$2"; }
fetch https://api.github.com/repos/cloudflare/cloudflared/releases/latest "$tmp/release"
tag=$(jq -er '.tag_name' "$tmp/release")
[[ $tag =~ ^[0-9]{4}\.[0-9]+\.[0-9]+$ ]] || die "Versão inesperada."
digest=$(jq -er --arg n "$asset" '.assets[] | select(.name==$n) | .digest' "$tmp/release") || die "SHA-256 indisponível."
[[ $digest =~ ^sha256:[0-9a-f]{64}$ ]] || die "Digest inválido."
check() { printf '%s  %s\n' "${digest#sha256:}" "$1" | sha256sum -c - >/dev/null 2>&1; }
if [[ -x $bin ]] && check "$bin"; then
    echo "cloudflared $tag já está atualizado."
    if [[ $mode == update ]]; then exit 0; fi
else
    fetch "https://github.com/cloudflare/cloudflared/releases/download/$tag/$asset" "$tmp/new"
    check "$tmp/new" || die "Falha ao verificar SHA-256. Binário descartado."
    chmod 755 "$tmp/new"
    "$tmp/new" --version | grep -F "version $tag " || die "Binário incompatível."
fi
if [[ $mode == install ]]; then
    if ! id cfconnector >/dev/null 2>&1; then
        addgroup -S cfconnector
        adduser -S -D -H -s /sbin/nologin -G cfconnector cfconnector
    fi
    mkdir -p "$dir"
    chown root:cfconnector "$dir"
    chmod 750 "$dir"
    if [[ -f $tmp/token ]]; then
        cp "$tmp/token" "$dir/.token.new"
        mv -f "$dir/.token.new" "$dir/token"
    fi
    cat > "$dir/config.yml" <<'YAML'
# As rotas são gerenciadas no painel da Cloudflare.
no-autoupdate: true
metrics: 127.0.0.1:49312
loglevel: info
YAML
    chown root:cfconnector "$dir/token" "$dir/config.yml"
    chmod 640 "$dir/token" "$dir/config.yml"
    cat > "$svc" <<'OPENRC'
#!/sbin/openrc-run
# Gerenciado por cloudflared-manager
description="Cloudflare Tunnel"
supervisor="supervise-daemon"
command="/usr/local/bin/cloudflared"
command_user="cfconnector:cfconnector"
command_args="tunnel --config /etc/cloudflared/config.yml --no-autoupdate --metrics 127.0.0.1:49312 run --token-file /etc/cloudflared/token"
respawn_delay=5
respawn_max=0
retry="TERM/35/KILL/5"
output_log="/var/log/cloudflared/cloudflared.log"
error_log="/var/log/cloudflared/cloudflared.log"
depend() {
    need net
    after firewall
}
start_pre() {
    checkpath -d -o cfconnector:cfconnector -m 750 /var/log/cloudflared
}
OPENRC
    chmod 755 "$svc"
    cat > /etc/logrotate.d/cloudflared <<'ROTATE'
/var/log/cloudflared/cloudflared.log {
    su cfconnector cfconnector
    weekly
    rotate 4
    compress
    missingok
    notifempty
    copytruncate
}
ROTATE
    chmod 644 /etc/logrotate.d/cloudflared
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
    awk '!/ # cf-manager-[a-z]+$/' "$tmp/old" > "$tmp/cron"
    # Sem restart agendado: cada restart derruba o túnel por até 35s. O check só reinicia se cair.
    cat >> "$tmp/cron" <<'CRON'
17 3 * * * /usr/local/sbin/cloudflared-manager update 2>&1 | PATH=/usr/bin:/bin:/usr/sbin:/sbin logger -t cf-update # cf-manager-update
*/5 * * * * /usr/local/sbin/cloudflared-manager check 2>&1 | PATH=/usr/bin:/bin:/usr/sbin:/sbin logger -t cf-check # cf-manager-check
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
