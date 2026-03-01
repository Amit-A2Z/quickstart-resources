#!/bin/bash
###############################################################################
# start-inspectors.sh — Launch MCP Inspector web UI for all 4 weather servers
# Accessible from host macOS via VM IP.
#
# Usage:  ./start-inspectors.sh          Start all inspectors
#         ./start-inspectors.sh stop     Stop all inspectors
###############################################################################
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PID_FILE="${SCRIPT_DIR}/.inspector-pids"
VM_IP=$(hostname -I | awk '{print $1}')

source "${SCRIPT_DIR}/tests/utils.sh"

# Server definitions: name -> stdio command
declare -A SERVERS=(
    [weather-server-python]="uv --directory ${SCRIPT_DIR}/weather-server-python run weather.py"
    [weather-server-typescript]="node ${SCRIPT_DIR}/weather-server-typescript/build/index.js"
    [weather-server-go]="${SCRIPT_DIR}/weather-server-go/weather-server-go"
    [weather-server-rust]="${SCRIPT_DIR}/weather-server-rust/target/release/weather"
)

declare -A CLIENT_PORTS=(
    [weather-server-python]=8200
    [weather-server-typescript]=8201
    [weather-server-go]=8202
    [weather-server-rust]=8203
)

declare -A PROXY_PORTS=(
    [weather-server-python]=8210
    [weather-server-typescript]=8211
    [weather-server-go]=8212
    [weather-server-rust]=8213
)

ORDER=(weather-server-python weather-server-typescript weather-server-go weather-server-rust)

cmd_stop() {
    print_header "Stopping all inspectors"

    if [[ -f "${PID_FILE}" ]]; then
        while IFS= read -r pid; do
            kill "${pid}" 2>/dev/null || true
        done < "${PID_FILE}"
        rm -f "${PID_FILE}"
    fi

    # Kill anything on our port ranges
    for port in 8200 8201 8202 8203 8210 8211 8212 8213; do
        local pids
        pids=$(lsof -ti:"${port}" 2>/dev/null) || true
        [[ -n "${pids}" ]] && kill -9 ${pids} 2>/dev/null || true
    done

    rm -f "${SCRIPT_DIR}"/.inspector-*.log
    print_success "All inspectors stopped"
}

cmd_start() {
    print_header "Starting MCP Inspector for all servers"
    cmd_stop 2>/dev/null || true
    sleep 1

    > "${PID_FILE}"

    # Allowed origins for the proxy: both localhost and external IP
    local allowed_origins="http://localhost,http://127.0.0.1,http://${VM_IP}"
    # Build full allowed origins list for all client ports
    for name in "${ORDER[@]}"; do
        local cp="${CLIENT_PORTS[${name}]}"
        allowed_origins="${allowed_origins},http://localhost:${cp},http://127.0.0.1:${cp},http://${VM_IP}:${cp}"
    done

    for name in "${ORDER[@]}"; do
        local cmd="${SERVERS[${name}]}"
        local cp="${CLIENT_PORTS[${name}]}"
        local pp="${PROXY_PORTS[${name}]}"
        local logfile="${SCRIPT_DIR}/.inspector-${name}.log"

        # Launch Inspector with auth disabled and all origins allowed
        DANGEROUSLY_OMIT_AUTH=true \
        ALLOWED_ORIGINS="${allowed_origins}" \
        CLIENT_PORT="${cp}" \
        SERVER_PORT="${pp}" \
            setsid npx @modelcontextprotocol/inspector \
                --transport stdio \
                -- ${cmd} \
                > "${logfile}" 2>&1 &
        local insp_pid=$!
        echo "${insp_pid}" >> "${PID_FILE}"

        sleep 3

        # socat forwarders: 0.0.0.0:port → localhost:port (Inspector binds to ::1)
        setsid socat TCP-LISTEN:${cp},fork,reuseaddr,bind=0.0.0.0 TCP:localhost:${cp} &
        echo "$!" >> "${PID_FILE}"

        setsid socat TCP-LISTEN:${pp},fork,reuseaddr,bind=0.0.0.0 TCP:localhost:${pp} &
        echo "$!" >> "${PID_FILE}"

        print_success "${name} → Inspector ready"
    done

    sleep 1

    echo ""
    print_header "Inspector URLs (open in browser on your Mac)"
    echo ""
    printf "%-28s %s\n" "SERVER" "URL"
    printf "%-28s %s\n" "------" "---"
    for name in "${ORDER[@]}"; do
        local cp="${CLIENT_PORTS[${name}]}"
        local pp="${PROXY_PORTS[${name}]}"
        printf "%-28s http://${VM_IP}:${cp}/?MCP_PROXY_PORT=${pp}\n" "${name}"
    done
    echo ""
    echo "After opening, fill in the server command in the Inspector UI and click Connect."
    echo ""
    print_header "Server commands to paste in Inspector UI"
    echo ""
    for name in "${ORDER[@]}"; do
        echo "  ${name}:"
        echo "    Command: $(echo "${SERVERS[${name}]}" | awk '{print $1}')"
        echo "    Args:    $(echo "${SERVERS[${name}]}" | cut -d' ' -f2-)"
        echo ""
    done
    echo "Use './start-inspectors.sh stop' to shut down."
}

case "${1:-start}" in
    start)  cmd_start ;;
    stop)   cmd_stop ;;
    *)      echo "Usage: $0 [start|stop]" ;;
esac
