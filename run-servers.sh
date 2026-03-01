#!/bin/bash
###############################################################################
# run-servers.sh — Master orchestrator for MCP quickstart servers & clients
#
# Usage:
#   ./run-servers.sh build            Install deps + build all projects
#   ./run-servers.sh test             Run smoke tests (no API key needed)
#   ./run-servers.sh start <name>     Start a server in stdio mode (foreground)
#   ./run-servers.sh sse <name>       Start a server with SSE proxy on its port
#   ./run-servers.sh sse-all          Start ALL servers with SSE (background)
#   ./run-servers.sh inspect <name>   Launch MCP Inspector for a server
#   ./run-servers.sh status           Show running servers and ports
#   ./run-servers.sh stop             Kill all background SSE servers
#   ./run-servers.sh list             List all available servers
###############################################################################
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PID_FILE="${SCRIPT_DIR}/.server-pids"

# Source test utilities for colors and helpers
source "${SCRIPT_DIR}/tests/utils.sh"

# ─── Server definitions ─────────────────────────────────────────────────────
declare -A SERVER_LANG=(
    [weather-server-python]="python"
    [weather-server-typescript]="typescript"
    [weather-server-go]="go"
    [weather-server-rust]="rust"
)

declare -A SSE_PORTS=(
    [weather-server-python]=8100
    [weather-server-typescript]=8101
    [weather-server-go]=8102
    [weather-server-rust]=8103
)

declare -A INSPECTOR_CLIENT_PORTS=(
    [weather-server-python]=8200
    [weather-server-typescript]=8201
    [weather-server-go]=8202
    [weather-server-rust]=8203
)

declare -A INSPECTOR_SERVER_PORTS=(
    [weather-server-python]=8210
    [weather-server-typescript]=8211
    [weather-server-go]=8212
    [weather-server-rust]=8213
)

ALL_SERVERS=(weather-server-python weather-server-typescript weather-server-go weather-server-rust)

# ─── Helper: get stdio command for a server ──────────────────────────────────
get_stdio_cmd() {
    local name=$1
    case "${name}" in
        weather-server-python)
            echo "uv --directory ${SCRIPT_DIR}/weather-server-python run weather.py"
            ;;
        weather-server-typescript)
            echo "node ${SCRIPT_DIR}/weather-server-typescript/build/index.js"
            ;;
        weather-server-go)
            echo "${SCRIPT_DIR}/weather-server-go/weather-server-go"
            ;;
        weather-server-rust)
            echo "${SCRIPT_DIR}/weather-server-rust/target/release/weather"
            ;;
        *)
            print_error "Unknown server: ${name}"
            exit 1
            ;;
    esac
}

# ─── Validate server name ───────────────────────────────────────────────────
validate_server() {
    local name=$1
    if [[ -z "${SERVER_LANG[${name}]+_}" ]]; then
        print_error "Unknown server: ${name}"
        echo "Available servers:"
        for s in "${ALL_SERVERS[@]}"; do
            echo "  - ${s} (${SERVER_LANG[${s}]}) → SSE port ${SSE_PORTS[${s}]}"
        done
        exit 1
    fi
}

# ─── build ───────────────────────────────────────────────────────────────────
cmd_build() {
    print_header "Building all MCP quickstart projects"

    # TypeScript weather server
    print_header "weather-server-typescript"
    cd "${SCRIPT_DIR}/weather-server-typescript"
    [ -d node_modules ] || npm ci --silent 2>&1
    npm run build --silent 2>&1
    print_success "weather-server-typescript built"

    # Python weather server
    print_header "weather-server-python"
    cd "${SCRIPT_DIR}/weather-server-python"
    uv sync --quiet 2>&1
    print_success "weather-server-python synced"

    # Go weather server
    print_header "weather-server-go"
    cd "${SCRIPT_DIR}/weather-server-go"
    go build -o weather-server-go . 2>&1
    print_success "weather-server-go built"

    # Rust weather server
    print_header "weather-server-rust"
    cd "${SCRIPT_DIR}/weather-server-rust"
    cargo build --release 2>&1
    print_success "weather-server-rust built"

    # TypeScript MCP client
    print_header "mcp-client-typescript"
    cd "${SCRIPT_DIR}/mcp-client-typescript"
    [ -d node_modules ] || npm ci --silent 2>&1
    npm run build --silent 2>&1
    print_success "mcp-client-typescript built"

    # Python MCP client
    print_header "mcp-client-python"
    cd "${SCRIPT_DIR}/mcp-client-python"
    uv sync --quiet 2>&1
    print_success "mcp-client-python synced"

    # Go MCP client
    print_header "mcp-client-go"
    cd "${SCRIPT_DIR}/mcp-client-go"
    go build -o mcp-client-go . 2>&1
    print_success "mcp-client-go built"

    # Rust MCP client
    print_header "mcp-client-rust"
    cd "${SCRIPT_DIR}/mcp-client-rust"
    cargo build --release 2>&1
    print_success "mcp-client-rust built"

    # Test helpers
    print_header "test helpers"
    cd "${SCRIPT_DIR}/tests/helpers"
    [ -d node_modules ] || npm ci --silent 2>&1
    npm run build --silent 2>&1
    print_success "test helpers built"

    echo ""
    print_success "All projects built successfully!"
}

# ─── test ────────────────────────────────────────────────────────────────────
cmd_test() {
    print_header "Running smoke tests"
    bash "${SCRIPT_DIR}/tests/smoke-test.sh"
}

# ─── start (stdio, foreground) ───────────────────────────────────────────────
cmd_start() {
    local name=$1
    validate_server "${name}"
    local cmd
    cmd=$(get_stdio_cmd "${name}")
    print_header "Starting ${name} (stdio, foreground)"
    echo "Command: ${cmd}"
    echo "Press Ctrl+C to stop"
    echo ""
    cd "${SCRIPT_DIR}"
    exec ${cmd}
}

# ─── sse (single server) ────────────────────────────────────────────────────
cmd_sse() {
    local name=$1
    validate_server "${name}"
    local port=${SSE_PORTS[${name}]}
    local cmd
    cmd=$(get_stdio_cmd "${name}")

    print_header "Starting ${name} with SSE on port ${port}"

    cd "${SCRIPT_DIR}"
    # Use supergateway for all servers (stdio-to-SSE bridge)
    exec npx supergateway --stdio "${cmd}" --port "${port}"
}

# ─── sse-all (all servers, background) ───────────────────────────────────────
cmd_sse_all() {
    print_header "Starting all servers with SSE (background)"

    # Kill any existing servers first
    cmd_stop 2>/dev/null || true

    cd "${SCRIPT_DIR}"
    > "${PID_FILE}"

    for name in "${ALL_SERVERS[@]}"; do
        local port=${SSE_PORTS[${name}]}
        local cmd
        cmd=$(get_stdio_cmd "${name}")
        local logfile="${SCRIPT_DIR}/.${name}.log"

        setsid npx supergateway --stdio "${cmd}" --port "${port}" \
            > "${logfile}" 2>&1 &

        local pid=$!
        echo "${name}:${pid}:${port}" >> "${PID_FILE}"
        print_success "${name} started on port ${port} (PID: ${pid})"
        sleep 1  # stagger to avoid race conditions
    done

    echo ""
    print_header "Server Summary"
    printf "%-30s %-8s %-8s %s\n" "SERVER" "PORT" "PID" "URL"
    printf "%-30s %-8s %-8s %s\n" "------" "----" "---" "---"
    while IFS=: read -r name pid port; do
        printf "%-30s %-8s %-8s %s\n" "${name}" "${port}" "${pid}" "http://localhost:${port}/sse"
    done < "${PID_FILE}"
    echo ""
    print_success "All servers running. Use './run-servers.sh stop' to stop them."
}

# ─── inspect ─────────────────────────────────────────────────────────────────
cmd_inspect() {
    local name=$1
    validate_server "${name}"
    local client_port=${INSPECTOR_CLIENT_PORTS[${name}]}
    local server_port=${INSPECTOR_SERVER_PORTS[${name}]}
    local cmd
    cmd=$(get_stdio_cmd "${name}")

    print_header "Launching Inspector for ${name}"
    echo "Inspector UI:    http://localhost:${client_port}"
    echo "Proxy endpoint:  http://localhost:${server_port}"
    echo ""

    cd "${SCRIPT_DIR}"
    CLIENT_PORT="${client_port}" SERVER_PORT="${server_port}" \
        npx @modelcontextprotocol/inspector --transport stdio -- ${cmd}
}

# ─── status ──────────────────────────────────────────────────────────────────
cmd_status() {
    print_header "Server Status"

    if [[ ! -f "${PID_FILE}" ]]; then
        echo "No servers are running (no PID file found)"
        return
    fi

    printf "%-30s %-8s %-8s %-10s %s\n" "SERVER" "PORT" "PID" "STATUS" "URL"
    printf "%-30s %-8s %-8s %-10s %s\n" "------" "----" "---" "------" "---"

    while IFS=: read -r name pid port; do
        if kill -0 "${pid}" 2>/dev/null; then
            local status="RUNNING"
            local url="http://localhost:${port}/sse"
        else
            local status="STOPPED"
            local url="-"
        fi
        printf "%-30s %-8s %-8s %-10s %s\n" "${name}" "${port}" "${pid}" "${status}" "${url}"
    done < "${PID_FILE}"
}

# ─── stop ────────────────────────────────────────────────────────────────────
cmd_stop() {
    print_header "Stopping all servers"

    if [[ ! -f "${PID_FILE}" ]]; then
        echo "No servers are running (no PID file found)"
    else
        while IFS=: read -r name pid port; do
            if kill -0 "${pid}" 2>/dev/null; then
                # Kill the process group to get child processes too
                kill -- -"${pid}" 2>/dev/null || kill "${pid}" 2>/dev/null || true
                print_success "Stopped ${name} (PID: ${pid})"
            else
                echo "  ${name} (PID: ${pid}) already stopped"
            fi
        done < "${PID_FILE}"
        rm -f "${PID_FILE}"
    fi

    # Also kill anything still bound to our SSE ports
    for port in 8100 8101 8102 8103; do
        local pids
        pids=$(lsof -ti:"${port}" 2>/dev/null) || true
        if [[ -n "${pids}" ]]; then
            kill -9 ${pids} 2>/dev/null || true
            echo "  Cleaned up stale process on port ${port}"
        fi
    done

    # Clean up log files
    rm -f "${SCRIPT_DIR}"/.weather-server-*.log
    print_success "All servers stopped"
}

# ─── list ────────────────────────────────────────────────────────────────────
cmd_list() {
    print_header "Available MCP Servers"
    printf "%-30s %-12s %-8s %-8s %s\n" "SERVER" "LANGUAGE" "SSE" "INSP_UI" "INSP_PROXY"
    printf "%-30s %-12s %-8s %-8s %s\n" "------" "--------" "---" "-------" "----------"
    for name in "${ALL_SERVERS[@]}"; do
        printf "%-30s %-12s %-8s %-8s %s\n" \
            "${name}" \
            "${SERVER_LANG[${name}]}" \
            "${SSE_PORTS[${name}]}" \
            "${INSPECTOR_CLIENT_PORTS[${name}]}" \
            "${INSPECTOR_SERVER_PORTS[${name}]}"
    done
}

# ─── Main dispatch ───────────────────────────────────────────────────────────
case "${1:-help}" in
    build)      cmd_build ;;
    test)       cmd_test ;;
    start)      cmd_start "${2:?Usage: $0 start <server-name>}" ;;
    sse)        cmd_sse "${2:?Usage: $0 sse <server-name>}" ;;
    sse-all)    cmd_sse_all ;;
    inspect)    cmd_inspect "${2:?Usage: $0 inspect <server-name>}" ;;
    status)     cmd_status ;;
    stop)       cmd_stop ;;
    list)       cmd_list ;;
    help|*)
        echo "MCP Quickstart Server Orchestrator"
        echo ""
        echo "Usage: $0 <command> [args]"
        echo ""
        echo "Commands:"
        echo "  build            Install deps + build all projects"
        echo "  test             Run smoke tests (no API key needed)"
        echo "  start <name>     Start a server in stdio mode (foreground)"
        echo "  sse <name>       Start a server with SSE proxy on its port"
        echo "  sse-all          Start ALL servers with SSE (background)"
        echo "  inspect <name>   Launch MCP Inspector UI for a server"
        echo "  status           Show running servers and ports"
        echo "  stop             Kill all background SSE servers"
        echo "  list             List all servers with port assignments"
        echo ""
        echo "Servers:"
        for s in "${ALL_SERVERS[@]}"; do
            echo "  ${s} (${SERVER_LANG[${s}]}) → SSE:${SSE_PORTS[${s}]} Inspector:${INSPECTOR_CLIENT_PORTS[${s}]}"
        done
        ;;
esac
