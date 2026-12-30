#!/bin/sh
set -eu

usage() {
    cat <<'EOF'
Usage: sh nginx.sh <command> [service]
Services: nginx_01, nginx_02, nginx_ui

  check [service]      Validate Compose and run nginx -t in temporary containers.
  up [service]         Validate, start, wait for health and show container status.
  recreate <service>   Validate and recreate one service with the current .env.
  reload <service>     Validate and reload Nginx in a running container.
  restart <service>    Restart one service using its existing container settings.
  status [service]     Show containers, including stopped containers.
  logs [service]       Show the last 100 log lines per service.
  install-secret       Print the Nginx UI first-run installation secret.
  migrate              Start all services and remove old Compose orphans.
  help                 Show this help.

NGINX_ENV_FILE may select another env file. Relative paths use the project root.
EOF
}

usage_error() {
    usage >&2
    exit 2
}

compose() {
    if [ -n "${NGINX_ENV_FILE:-}" ]; then
        docker compose --env-file "$NGINX_ENV_FILE" "$@"
    else
        docker compose "$@"
    fi
}

check() {
    compose config -q
    if [ "$#" -eq 0 ]; then
        set -- nginx_01 nginx_02 nginx_ui
    fi
    for service do
        compose run --rm --no-deps -T --entrypoint nginx "$service" -t
    done
}

[ "$#" -le 2 ] || usage_error
action=${1:-help}
case "$action" in
    help|-h|--help) usage; exit 0 ;;
    check|up|recreate|reload|restart|status|logs|install-secret|migrate) ;;
    *) usage_error ;;
esac
case "${2:-}" in
    ''|nginx_01|nginx_02|nginx_ui) ;;
    *) usage_error ;;
esac
case "$action" in
    recreate|reload|restart) [ -n "${2:-}" ] || usage_error ;;
    install-secret|migrate) [ -z "${2:-}" ] || usage_error ;;
esac

if [ -n "${2:-}" ]; then
    set -- "$2"
else
    set --
fi
CDPATH='' cd "$(dirname "$0")/.."

case "$action" in
    check)
        check "$@"
        ;;
    up)
        check "$@"
        compose up -d --wait "$@"
        compose ps -a "$@"
        ;;
    recreate)
        check "$1"
        compose up -d --wait --force-recreate "$1"
        compose ps -a "$1"
        ;;
    reload)
        compose exec -T "$1" nginx -t
        compose exec -T "$1" nginx -s reload
        ;;
    restart)
        compose restart "$1"
        ;;
    status)
        compose ps -a "$@"
        ;;
    logs)
        compose logs --tail=100 "$@"
        ;;
    install-secret)
        MSYS2_ARG_CONV_EXCL=/etc/nginx-ui/.install_secret \
            compose exec -T nginx_ui cat /etc/nginx-ui/.install_secret
        ;;
    migrate)
        check
        compose up -d --wait --remove-orphans
        compose ps -a
        ;;
esac
