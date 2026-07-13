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
# PPTP 内网代理关闭脚本（Mac 端）
# 清空虚拟机 NAT 规则 + 删除 Mac 内网路由 + 断开 PPTP
# ============================================================
set -e

# ===== 配置区 =====
VM_VMX="$HOME/Virtual Machines.localized/Ubuntu 64-bit Arm Server 24.04.4.vmwarevm/Ubuntu 64-bit Arm Server 24.04.4.vmx"
                                    # 虚拟机 .vmx 文件路径（与 vpn-intranet-on.sh 保持一致）
# ===================
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# ---- 1. 读取状态 ----
if [ ! -f /tmp/vpn-state.txt ]; then
    log_error "未找到 VPN 状态文件，可能未开启内网代理"
    log_info "请手动清理:"
    log_info "  sudo route delete -net 10.0.0.0/8"
    log_info "  重新开启请执行: vpn-on"
fi

source /tmp/vpn-state.txt

log_info "读取 VPN 状态:"
log_info "  虚拟机: ${VM_IP}"
log_info "  内网网段: ${INTRANET}"

# ---- 2. 清空虚拟机内网路由和 NAT 规则 ----
log_info "清空虚拟机内网路由和 NAT 规则..."

cat <<'VMSCRIPT' | ssh ${VM_USER}@${VM_IP} "sudo tee /tmp/vpn-nat-cleanup.sh" > /dev/null
#!/bin/bash
ip route del INTRANET_PLACEHOLDER dev ppp0 2>/dev/null || true
iptables -t nat -F
iptables -F
iptables -t mangle -F
echo "done"
VMSCRIPT

ssh ${VM_USER}@${VM_IP} "sudo sed -i 's#INTRANET_PLACEHOLDER#${INTRANET}#g' /tmp/vpn-nat-cleanup.sh"
ssh -t ${VM_USER}@${VM_IP} "sudo bash /tmp/vpn-nat-cleanup.sh" 2>/dev/null || log_warn "清空虚拟机配置失败"

# ---- 3. 断开 PPTP ----
log_info "断开虚拟机 PPTP..."
ssh -t ${VM_USER}@${VM_IP} "sudo poff vpn-connection" 2>/dev/null || log_warn "PPTP 断开失败（可能已断开）"

# ---- 4. 删除 Mac 内网路由 ----
log_info "删除 Mac 内网路由: ${INTRANET} → ${VM_IP}"
sudo route delete -net ${INTRANET} ${VM_IP} 2>/dev/null || log_warn "路由可能已不存在"

# ---- 5. 清理状态文件 ----
rm -f /tmp/vpn-state.txt

# ---- 6. 验证 ----
log_info "验证网络恢复..."
PUBLIC_IP=$(curl -s --connect-timeout 5 ifconfig.me 2>/dev/null || echo "无法获取")
if [ "$PUBLIC_IP" != "无法获取" ]; then
    log_info "外网出口 IP: ${PUBLIC_IP}（正常网络）"
else
    log_warn "无法验证外网连接"
fi

echo ""
echo "=========================================="
echo "  PPTP 内网代理已关闭"
echo "  Mac 内网路由已删除"
echo "  PPTP 已断开"
echo "  重新开启请执行: vpn-on"
echo "=========================================="

# ---- 7. 关闭虚拟机 ----
if command -v vmrun &>/dev/null; then
    VM_VMX_EXPANDED=$(eval echo "${VM_VMX}")
    if vmrun list 2>/dev/null | grep -qF "${VM_VMX_EXPANDED}"; then
        echo ""
        echo "虚拟机仍在运行，请选择操作："
        echo "  1) 关机 — 完整关闭，换网络环境更稳妥（推荐）"
        echo "  2) 挂起 — 保存状态到磁盘，恢复更快但换网络可能需重新获取 IP"
        echo "  3) 不处理 — 虚拟机继续运行"
        read -p "请选择 [1/2/3]（默认 1）: " VM_ACTION
        VM_ACTION=${VM_ACTION:-1}
        case "$VM_ACTION" in
            1)
                log_info "关闭虚拟机（soft 关机）..."
                vmrun stop "$VM_VMX_EXPANDED" soft 2>/dev/null && log_info "虚拟机已关机" || log_warn "虚拟机关机失败"
                ;;
            2)
                log_info "挂起虚拟机（soft 挂起）..."
                vmrun suspend "$VM_VMX_EXPANDED" soft 2>/dev/null && log_info "虚拟机已挂起" || log_warn "虚拟机挂起失败"
                ;;
            3)
                log_info "虚拟机继续运行"
                ;;
            *)
                log_warn "无效选择，虚拟机继续运行"
                ;;
        esac
    fi
fi
