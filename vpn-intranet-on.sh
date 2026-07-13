#!/bin/bash
# Copyright 2024-2026 Tim Zhang
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
# ============================================================
# PPTP 内网代理开启脚本（Mac 端）
# 仅代理 10.0.0.0/8 内网流量，其他流量走正常网络
# 自动发现虚拟机 IP，换网络环境无需修改脚本
# ============================================================
set -e

# ===== 配置区 =====
VM_USER="your_vm_username"           # 虚拟机用户名
VM_HOSTNAME="your_vm_hostname"       # 虚拟机主机名（在虚拟机内 hostname 命令查看）
VPN_DOMAIN="vpn.example.com"         # PPTP 服务器域名
VM_NIC="enp2s0"                      # 虚拟机网卡名
INTRANET="10.0.0.0/8"               # 需要代理的内网网段
VM_VMX="$HOME/Virtual Machines.localized/Ubuntu 64-bit Arm Server 24.04.4.vmwarevm/Ubuntu 64-bit Arm Server 24.04.4.vmx"
                                    # 虚拟机 .vmx 文件路径（在 Finder 中右键 VM → 显示包内容可找到）
# ===================

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# ---- 0. 自动启动虚拟机 ----
if ! command -v vmrun &>/dev/null; then
    log_error "vmrun 未找到，请确认 VMware Fusion Pro 已安装"
    exit 1
fi

# 展开 $HOME 为绝对路径，vmrun 需要完整路径
VM_VMX_EXPANDED=$(eval echo "${VM_VMX}")

# 检查 VM 是否已在运行
VM_RUNNING=false
if vmrun list 2>/dev/null | grep -qF "${VM_VMX_EXPANDED}"; then
    VM_RUNNING=true
    log_info "虚拟机已在运行"
fi

if [ "$VM_RUNNING" = false ]; then
    if [ ! -f "$VM_VMX_EXPANDED" ]; then
        log_error "虚拟机文件不存在: ${VM_VMX_EXPANDED}"
        log_error "请检查脚本配置区 VM_VMX 路径"
        exit 1
    fi
    log_info "启动虚拟机（无界面模式）..."
    vmrun start "$VM_VMX_EXPANDED" nogui 2>/dev/null
    log_info "等待虚拟机启动就绪..."
fi

# 等待 SSH 可用（最长 90 秒）
SSH_READY=false
for i in $(seq 1 30); do
    # 先尝试 mDNS 解析获取 IP
    VM_IP=$(ping -c 1 -t 1 ${VM_HOSTNAME}.local 2>/dev/null | grep "bytes from" | sed 's/.*from \([0-9.]*\).*/\1/' | head -1 || true)
    if [ -n "$VM_IP" ] && ssh -o ConnectTimeout=2 -o BatchMode=yes ${VM_USER}@${VM_IP} "echo ok" &>/dev/null; then
        SSH_READY=true
        log_info "虚拟机已就绪 (${VM_IP})"
        break
    fi
    sleep 3
done

if [ "$SSH_READY" = false ]; then
    log_error "虚拟机启动超时，SSH 不可达"
    log_error "请检查虚拟机是否正常启动，或手动在 VMware 中启动后重试"
    exit 1
fi

# ---- 1. 自动查找虚拟机 IP ----
log_info "查找虚拟机 IP..."

# 方法1：通过 mDNS 解析（macOS 原生支持 .local）
VM_IP=$(ping -c 1 -t 1 ${VM_HOSTNAME}.local 2>/dev/null | grep "bytes from" | sed 's/.*from \([0-9.]*\).*/\1/' | head -1 || true)

if [ -n "$VM_IP" ]; then
    log_info "通过 mDNS 找到虚拟机: ${VM_HOSTNAME}.local → ${VM_IP}"
else
    # 方法2：并发 SSH 扫描当前网段
    log_info "mDNS 未找到，扫描本地网段..."
    MY_IP=$(ifconfig en0 2>/dev/null | grep "inet " | awk '{print $2}' || true)
    if [ -z "$MY_IP" ]; then
        log_error "无法获取本机 IP，请检查网络连接"
        exit 1
    fi
    SUBNET_PREFIX=$(echo $MY_IP | awk -F. '{print $1"."$2"."$3}')
    log_info "本机 IP: ${MY_IP}，扫描 ${SUBNET_PREFIX}.0/24 ..."

    rm -f /tmp/vm-ip-found.txt
    FOUND=false

    # 并发扫描，每批20个IP
    for i in $(seq 1 254); do
        (
            if ssh -o ConnectTimeout=1 -o BatchMode=yes -o StrictHostKeyChecking=no ${VM_USER}@${SUBNET_PREFIX}.${i} "echo ok" > /dev/null 2>&1; then
                echo "${SUBNET_PREFIX}.${i}" > /tmp/vm-ip-found.txt
            fi
        ) &
        if (( i % 20 == 0 )); then
            wait
            if [ -f /tmp/vm-ip-found.txt ]; then
                VM_IP=$(cat /tmp/vm-ip-found.txt)
                rm -f /tmp/vm-ip-found.txt
                FOUND=true
                log_info "找到虚拟机: ${VM_IP}"
                break
            fi
        fi
    done

    if [ "$FOUND" = false ]; then
        wait
        if [ -f /tmp/vm-ip-found.txt ]; then
            VM_IP=$(cat /tmp/vm-ip-found.txt)
            rm -f /tmp/vm-ip-found.txt
            FOUND=true
            log_info "找到虚拟机: ${VM_IP}"
        fi
    fi

    if [ "$FOUND" = false ]; then
        log_error "无法找到虚拟机，请确认 VMware 和虚拟机已启动"
        exit 1
    fi
fi

# ---- 2. 检查虚拟机连通性 ----
log_info "虚拟机: ${VM_IP}，检查连通性..."
if ! ping -c 1 -W 3 ${VM_IP} > /dev/null 2>&1; then
    log_error "虚拟机 ${VM_IP} 不可达"
    exit 1
fi

# ---- 3. 检查/建立虚拟机 PPTP 连接 ----
log_info "检查虚拟机 PPTP 连接状态..."
PPP_STATE=$(ssh -o ConnectTimeout=5 ${VM_USER}@${VM_IP} "ip addr show ppp0 2>/dev/null | grep -E 'UP,LOWER_UP|inet '" || true)

if [ -n "$PPP_STATE" ]; then
    log_info "PPTP 已连接，跳过连接步骤"
else
    log_info "PPTP 未连接，尝试自动连接..."

    # 先断开可能残留的旧连接
    ssh ${VM_USER}@${VM_IP} "sudo poff -a 2>/dev/null || true"
    sleep 2

    # 尝试通过 SSH 启动 PPTP
    ssh ${VM_USER}@${VM_IP} "which screen >/dev/null 2>&1 || sudo apt install -y screen" > /dev/null 2>&1
    ssh ${VM_USER}@${VM_IP} "screen -dmS pptp sudo pon vpn-connection"

    log_info "等待 PPTP 连接建立..."
    CONNECTED=false
    for i in $(seq 1 20); do
        PPP_STATE=$(ssh ${VM_USER}@${VM_IP} "ip addr show ppp0 2>/dev/null | grep -E 'UP,LOWER_UP|inet '" || true)
        if [ -n "$PPP_STATE" ]; then
            log_info "PPTP 连接成功！"
            CONNECTED=true
            break
        fi
        sleep 2
    done

    if [ "$CONNECTED" = false ]; then
        log_warn "PPTP 自动连接失败（SSH 远程启动 PPTP 可能因 GRE 限制失败）"
        log_warn "请在虚拟机控制台中执行: sudo pon vpn-connection"
        log_warn "连接成功后重新运行 vpn-on 即可"
        exit 1
    fi
fi

# ---- 4. 配置虚拟机内网路由 + NAT 转发 ----
log_info "配置虚拟机内网路由和 NAT 转发..."

cat <<'VMSCRIPT' | ssh ${VM_USER}@${VM_IP} "sudo tee /tmp/vpn-nat-setup.sh" > /dev/null
#!/bin/bash
# 添加内网路由走 ppp0
ip route add INTRANET_PLACEHOLDER dev ppp0 2>/dev/null || true

# 降低 ppp0 的 MTU，避免大包在 PPTP 隧道中被分片丢失
ip link set ppp0 mtu 1400 2>/dev/null || true

# NAT 转发
iptables -t nat -F
iptables -F
iptables -t nat -A POSTROUTING -o ppp0 -j MASQUERADE

# FORWARD 规则
iptables -A FORWARD -i VM_NIC_PLACEHOLDER -o ppp0 -j ACCEPT
iptables -A FORWARD -i ppp0 -o VM_NIC_PLACEHOLDER -m state --state RELATED,ESTABLISHED -j ACCEPT

# TCP MSS 钳制：解决 PPTP 隧道 MTU 较小导致大包被丢弃的问题
iptables -t mangle -F
iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -o ppp0 -j TCPMSS --clamp-mss-to-pmtu

echo "done"
VMSCRIPT

ssh ${VM_USER}@${VM_IP} "sudo sed -i 's#INTRANET_PLACEHOLDER#${INTRANET}#g; s#VM_NIC_PLACEHOLDER#${VM_NIC}#g' /tmp/vpn-nat-setup.sh"
ssh -t ${VM_USER}@${VM_IP} "sudo bash /tmp/vpn-nat-setup.sh" 2>/dev/null

# 验证 NAT
NAT_CHECK=$(ssh ${VM_USER}@${VM_IP} "sudo iptables -t nat -L POSTROUTING -n" | grep MASQUERADE || true)
if [ -n "$NAT_CHECK" ]; then
    log_info "虚拟机 NAT 配置成功"
else
    log_error "虚拟机 NAT 配置失败"
    exit 1
fi

# ---- 5. 配置 Mac 内网路由 ----
log_info "配置 Mac 内网路由: ${INTRANET} → ${VM_IP}"

# 先删除可能存在的旧路由
sudo route delete -net ${INTRANET} 2>/dev/null || true

# 添加内网网段走虚拟机
sudo route add -net ${INTRANET} ${VM_IP}

# 验证路由
ROUTE_CHECK=$(netstat -rn | grep "^10" | grep "${VM_IP}" || true)
if [ -n "$ROUTE_CHECK" ]; then
    log_info "Mac 内网路由配置成功"
else
    log_warn "Mac 内网路由可能未配置成功，请检查: netstat -rn | grep '^10'"
fi

# ---- 6. 验证 ----
log_info "验证网络连通性..."
sleep 1

PUBLIC_IP=$(curl -s --connect-timeout 5 ifconfig.me 2>/dev/null || echo "无法获取")
if [ "$PUBLIC_IP" != "无法获取" ]; then
    log_info "外网出口 IP: ${PUBLIC_IP}（正常网络）"
else
    log_warn "无法验证外网连接"
fi

echo ""
echo "=========================================="
echo "  PPTP 内网代理已开启"
echo "  ${INTRANET} → ${VM_IP} (虚拟机 → PPTP)"
echo "  其他流量走正常网络"
echo "  关闭请执行: vpn-off"
echo "=========================================="

# 保存状态
cat > /tmp/vpn-state.txt <<STATE
VM_IP=${VM_IP}
VM_USER=${VM_USER}
VPN_DOMAIN=${VPN_DOMAIN}
VM_NIC=${VM_NIC}
INTRANET=${INTRANET}
STATE
