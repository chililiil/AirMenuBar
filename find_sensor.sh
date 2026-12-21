#!/usr/bin/env bash
set -euo pipefail

# 零依赖局域网/手机热点自动发现大金空气检测仪（BRY88AX151K）脚本
# 仅使用 macOS 自带的 ifconfig / arp / curl / xargs，无需安装 Python 或 Xcode CLT

echo "正在扫描当前局域网 / 手机热点中的大金空气检测仪..."
echo "（请确保 Mac 与检测仪连接在同一个 Wi-Fi 或手机热点下）"
echo ""

ip_to_int() {
    local IFS=.
    read -r a b c d <<< "$1"
    echo $(( (a << 24) | (b << 16) | (c << 8) | d ))
}

int_to_ip() {
    local n=$1
    echo "$(( (n >> 24) & 255 )).$(( (n >> 16) & 255 )).$(( (n >> 8) & 255 )).$(( n & 255 ))"
}

CANDIDATES_FILE="$(mktemp /tmp/airmenubar_scan_ips.XXXXXX)"
FOUND_FILE="$(mktemp /tmp/airmenubar_scan_found.XXXXXX)"
cleanup() {
    rm -f "${CANDIDATES_FILE}" "${FOUND_FILE}"
}
trap cleanup EXIT

# 1. 先收集 ARP 缓存中的局域网 IP（最快命中）
arp -an 2>/dev/null | sed -n 's/.*(\([0-9]\{1,3\}\.[0-9]\{1,3\}\.[0-9]\{1,3\}\.[0-9]\{1,3\}\)).*/\1/p' >> "${CANDIDATES_FILE}" || true

# 2. 枚举本机所有活跃 IPv4 网卡网段（兼容 iPhone 热点 /28、Android 热点 /24、家用路由器 /24）
SELF_IPS=""
while read -r line; do
    ip="$(echo "$line" | awk '{print $2}')"
    mask_hex="$(echo "$line" | awk '{print $4}')"
    [[ -z "$ip" || -z "$mask_hex" ]] && continue
    # 跳过回环地址与链路本地地址
    [[ "$ip" == 127.* || "$ip" == 169.254.* ]] && continue

    SELF_IPS="${SELF_IPS} ${ip} "
    ip_int="$(ip_to_int "$ip")"
    mask_int=$(( mask_hex ))
    net_int=$(( ip_int & mask_int ))
    bcast_int=$(( net_int | (~mask_int & 0xffffffff) ))
    host_count=$(( bcast_int - net_int - 1 ))

    if (( host_count <= 0 )); then
        continue
    fi

    # 若子网大于 /24（如 /16），仅扫描本机所在的 /24，避免耗时过长
    if (( host_count > 254 )); then
        start_int=$(( (ip_int & 0xffffff00) + 1 ))
        end_int=$(( (ip_int & 0xffffff00) + 254 ))
    else
        start_int=$(( net_int + 1 ))
        end_int=$(( bcast_int - 1 ))
    fi

    echo "检测到本机网段：$(int_to_ip "$start_int") - $(int_to_ip "$end_int")（本机 ${ip}）"
    for (( cur = start_int; cur <= end_int; cur++ )); do
        cand="$(int_to_ip "$cur")"
        if [[ "$cand" != "$ip" ]]; then
            echo "$cand" >> "${CANDIDATES_FILE}"
        fi
    done
done < <(ifconfig | grep -E '^\s*inet [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+ netmask 0x')

# 去重并过滤本机 IP
sort -u "${CANDIDATES_FILE}" -o "${CANDIDATES_FILE}"
TOTAL="$(wc -l < "${CANDIDATES_FILE}" | tr -d ' ')"

if [[ "${TOTAL}" -eq 0 ]]; then
    echo "未检测到可用的局域网网卡，请检查 Wi-Fi 或手机热点连接。"
    exit 1
fi

echo "共探测 ${TOTAL} 个地址（并发 32，强制绕过本机代理）..."
echo ""

probe_one() {
    local target_ip="$1"
    local out_file="$2"
    local resp
    resp="$(curl --noproxy '*' --connect-timeout 1 --max-time 2 -sS -X POST \
        -H 'Content-Type: application/json' \
        -d '{"action":"status.get","params":{}}' \
        "http://${target_ip}/api/v1/command" 2>/dev/null || true)"

    if [[ -n "$resp" ]] && echo "$resp" | grep -q '"sensors"' && echo "$resp" | grep -Eq '"co2"|"pm25"|"BRY88"|"daikin"'; then
        local model name co2 pm25
        model="$(echo "$resp" | sed -n 's/.*"hardware_model":"\([^"]*\)".*/\1/p')"
        name="$(echo "$resp" | sed -n 's/.*"name":"\([^"]*\)".*/\1/p')"
        co2="$(echo "$resp" | sed -n 's/.*"co2":{[^}]*"value":\([0-9.]*\).*/\1/p')"
        pm25="$(echo "$resp" | sed -n 's/.*"pm25":{[^}]*"value":\([0-9.]*\).*/\1/p')"
        echo "${target_ip}|${name:-AirSensor}|${model:-BRY88AX151K}|${co2:---}|${pm25:---}" >> "${out_file}"
    fi
}

export -f probe_one

# 并发探测
xargs -P 32 -I {} bash -c 'probe_one "$1" "$2"' _ {} "${FOUND_FILE}" < "${CANDIDATES_FILE}"

if [[ -s "${FOUND_FILE}" ]]; then
    echo "发现以下大金空气检测仪："
    echo "------------------------------------------------------------"
    while IFS='|' read -r ip name model co2 pm25; do
        echo "  IP 地址 : ${ip}"
        echo "  设备    : ${name} (${model})"
        echo "  当前读数: CO₂ ${co2} ppm · PM2.5 ${pm25} µg/m³"
        echo "  WebUI   : http://${ip}"
        echo "------------------------------------------------------------"
    done < <(sort -u "${FOUND_FILE}")
else
    echo "未发现大金空气检测仪。"
    echo "请排查："
    echo "  1. Mac 与检测仪是否连接在同一个 Wi-Fi / 手机热点下；"
    echo "  2. 手机热点是否开启了“AP 隔离 / 客户端隔离”（部分安卓机型存在）；"
    echo "  3. 检测仪是否已完成开机连网（Wi-Fi 指示灯正常）。"
    exit 1
fi
