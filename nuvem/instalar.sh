#!/usr/bin/env bash
# WhatsSend: instalação em servidor Linux (Ubuntu 22.04 ou 24.04), para ficar ligado 24 horas.
# Uso:  curl -fsSL https://raw.githubusercontent.com/caioramos1985/Whatsapp/main/nuvem/instalar.sh | sudo bash
# Rodar de novo atualiza o programa e preserva dados, conexão do WhatsApp e senha.
set -euo pipefail

REPO="https://raw.githubusercontent.com/caioramos1985/Whatsapp/main"
BASE=/opt/whatssend
DATA=/var/lib/whatssend
ENVF=/etc/whatssend.env
NODE_VER=22.12.0

[ "$(id -u)" = "0" ] || { echo "Rode com sudo."; exit 1; }
say() { printf '\n== %s\n' "$*"; }

say "Instalando utilitários"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y >/dev/null
apt-get install -y curl unzip xz-utils ca-certificates debian-keyring debian-archive-keyring apt-transport-https gnupg >/dev/null

say "Instalando o Node.js $NODE_VER"
case "$(uname -m)" in
  x86_64) ARCH=x64 ;;
  aarch64|arm64) ARCH=arm64 ;;
  *) echo "Processador não suportado: $(uname -m)"; exit 1 ;;
esac
mkdir -p "$BASE"
if [ ! -x "$BASE/node/bin/node" ] || [ "$("$BASE/node/bin/node" -v)" != "v$NODE_VER" ]; then
  curl -fsSL "https://nodejs.org/dist/v$NODE_VER/node-v$NODE_VER-linux-$ARCH.tar.xz" -o /tmp/node.tar.xz
  rm -rf "$BASE/node.novo" && mkdir -p "$BASE/node.novo"
  tar -xJf /tmp/node.tar.xz -C "$BASE/node.novo" --strip-components=1
  rm -rf "$BASE/node" && mv "$BASE/node.novo" "$BASE/node" && rm -f /tmp/node.tar.xz
fi
export PATH="$BASE/node/bin:$PATH"

say "Baixando o WhatsSend"
curl -fsSL "$REPO/whatssend.zip" -o /tmp/whatssend.zip
rm -rf /tmp/whatssend.novo && mkdir -p /tmp/whatssend.novo
unzip -q /tmp/whatssend.zip -d /tmp/whatssend.novo
SRC=/tmp/whatssend.novo/WhatsSend/programa
[ -f "$SRC/server.mjs" ] || { echo "Pacote inesperado: server.mjs não encontrado."; exit 1; }
mkdir -p "$BASE/programa"
# Mantém node_modules entre atualizações; troca o restante.
find "$BASE/programa" -mindepth 1 -maxdepth 1 ! -name node_modules -exec rm -rf {} +
cp -r "$SRC"/. "$BASE/programa"/
rm -rf "$BASE/programa/ferramentas" /tmp/whatssend.novo /tmp/whatssend.zip

say "Instalando os componentes"
(cd "$BASE/programa" && npm install --omit=dev --no-audit --no-fund >/dev/null)

say "Configurando"
id whatssend >/dev/null 2>&1 || useradd --system --home "$DATA" --shell /usr/sbin/nologin whatssend
mkdir -p "$DATA"
chown -R whatssend:whatssend "$DATA"
chmod 700 "$DATA"
if [ ! -f "$ENVF" ]; then
  SENHA="$(tr -dc 'A-HJ-NP-Za-km-z2-9' </dev/urandom | head -c 16)"
  cat > "$ENVF" <<EOT
CADENCIA_NUVEM=1
CADENCIA_HOST=127.0.0.1
CADENCIA_SENHA=$SENHA
CADENCIA_DADOS=$DATA
PORT=3210
TZ=America/Sao_Paulo
EOT
  chmod 600 "$ENVF"
fi
SENHA="$(grep '^CADENCIA_SENHA=' "$ENVF" | cut -d= -f2-)"

cat > /etc/systemd/system/whatssend.service <<EOT
[Unit]
Description=WhatsSend
After=network-online.target
Wants=network-online.target

[Service]
User=whatssend
Group=whatssend
WorkingDirectory=$BASE/programa
EnvironmentFile=$ENVF
ExecStart=$BASE/node/bin/node server.mjs
Restart=always
RestartSec=5
NoNewPrivileges=true
ProtectSystem=full
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOT
systemctl daemon-reload
systemctl enable whatssend >/dev/null 2>&1
systemctl restart whatssend

say "Instalando o HTTPS (Caddy)"
if ! command -v caddy >/dev/null 2>&1; then
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -y >/dev/null
  apt-get install -y caddy >/dev/null
fi
IP="$(curl -fsS --max-time 10 https://api.ipify.org || curl -fsS --max-time 10 https://ifconfig.me)"
[ -n "$IP" ] || { echo "Não foi possível descobrir o IP público do servidor."; exit 1; }
DOM="${WHATSSEND_DOMINIO:-$(echo "$IP" | tr . -).sslip.io}"
cat > /etc/caddy/Caddyfile <<EOT
$DOM {
	encode gzip
	reverse_proxy 127.0.0.1:3210
}
EOT
systemctl enable caddy >/dev/null 2>&1
systemctl restart caddy

say "Liberando as portas 80 e 443 no servidor"
if command -v iptables >/dev/null 2>&1; then
  for P in 80 443; do
    iptables -C INPUT -p tcp --dport "$P" -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p tcp --dport "$P" -j ACCEPT
  done
  command -v netfilter-persistent >/dev/null 2>&1 && netfilter-persistent save >/dev/null 2>&1 || true
fi
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then ufw allow 80/tcp >/dev/null; ufw allow 443/tcp >/dev/null; fi

sleep 3
if curl -fsS --max-time 5 http://127.0.0.1:3210/login >/dev/null; then OK="no ar"; else OK="NÃO respondeu. Veja: journalctl -u whatssend -n 50"; fi

cat <<EOT

==================================================================
 WhatsSend instalado. Programa: $OK
 Endereço:  https://$DOM
 Senha:     $SENHA
------------------------------------------------------------------
 Guarde o endereço e a senha. Se o endereço não abrir, confira no
 painel do provedor se as portas 80 e 443 estão liberadas.
 Para atualizar no futuro, rode este mesmo comando de novo.
==================================================================
EOT
