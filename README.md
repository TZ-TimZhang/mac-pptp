# M3 Mac 通过 VMware Linux 虚拟机实现 PPTP 内网代理方案

[![Powered by OrcaRouter](https://img.shields.io/badge/Powered_by-OrcaRouter-2563eb)](https://www.orcarouter.ai/ref/ref_4ef868b4f927c7f17607)

## 架构概览

```
Mac（10.x 流量 → 虚拟机）→ Linux VM（NAT → PPTP）→ VPN 内网
Mac（其他流量 → 路由器）→ 正常网络
```

仅代理 `10.0.0.0/8` 内网流量，外网流量不受影响。

## 前置条件

- M3 Mac（ARM64 架构）
- VMware Fusion Pro（个人免费版，桥接模式）
- PPTP VPN 账号信息（域名、用户名、密码）

---

## 文件清单

| 文件 | 用途 |
|------|------|
| `vpn-intranet-on.sh` | Mac 端：开启内网代理 |
| `vpn-intranet-off.sh` | Mac 端：关闭内网代理 |
| `vm-setup.sh` | 虚拟机初始化（只需执行一次） |

---

## 第一步：安装 VMware Fusion

1. 访问 [VMware Fusion 下载页](https://www.vmware.com/products/desktop-hypervisor/workstation-and-fusion)
2. 下载 **ARM 版本**（Apple Silicon）
3. 安装并注册获取免费个人使用许可证

---

## 第二步：下载 Ubuntu ARM64 镜像

```bash
curl -L -o ~/Downloads/ubuntu-24.04-live-server-arm64.iso \
  https://cdimage.ubuntu.com/releases/24.04/release/ubuntu-24.04-live-server-arm64.iso
```

或访问 https://cdimage.ubuntu.com/releases/ 选择版本下载

---

## 第三步：创建虚拟机

| 配置项 | 推荐值 |
|--------|--------|
| 系统 | Ubuntu Server 24.04 LTS ARM64 |
| CPU | 2 核 |
| 内存 | 1 GB |
| 硬盘 | 10 GB |
| 网络 | **桥接模式（Bridged）** |

安装时注意：
- 设置用户名密码（如 `your_vm_username`）
- **勾选 Install OpenSSH Server**
- 不需要安装其他额外软件包

> ⚠️ 必须使用桥接模式，NAT 模式下 GRE 协议不通，PPTP 无法连接。

---

## 第四步：虚拟机内执行初始化脚本

将 `vm-setup.sh` 复制到虚拟机中执行：

```bash
bash vm-setup.sh
```

脚本会自动完成：
- 安装 PPTP 客户端
- 配置 PPTP 连接参数（域名、用户名、密码）
- 开启 IP 转发
- 创建路由配置脚本

另外安装 avahi-daemon（让 Mac 能通过 mDNS 发现虚拟机）：

```bash
sudo apt install -y avahi-daemon
```

---

## 第五步：Mac 端配置

### 5.1 配置 SSH 免密登录

```bash
ssh-keygen -t ed25519
ssh-copy-id your_vm_username@虚拟机IP
```

> 注：虚拟机 IP 会随网络环境变化，首次配置时用虚拟机当前 IP 即可。SSH 免密登录基于密钥，换 IP 后仍然有效（但首次连接新 IP 时需确认 host key）。

### 5.2 配置虚拟机 sudo 免密

```bash
ssh your_vm_username@虚拟机IP
sudo bash -c 'echo "your_vm_username ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/your_vm_username'
exit
```

### 5.3 更新脚本配置

确认 `vpn-intranet-on.sh` 配置区中的值与实际环境一致：

```bash
VM_USER="your_vm_username"           # 虚拟机用户名
VM_HOSTNAME="your_vm_hostname"       # 虚拟机主机名（在虚拟机内 hostname 命令查看）
VPN_DOMAIN="vpn.example.com"         # PPTP 服务器域名
VM_NIC="enp2s0"                      # 虚拟机网卡名（ip link 查看）
INTRANET="10.0.0.0/8"               # 需要代理的内网网段
VM_VMX="..."                         # 虚拟机 .vmx 文件路径
```

> ⚠️ **VM_IP 不再需要手动配置**。脚本自动通过 mDNS（`主机名.local`）查找虚拟机 IP，秒级完成。如果 mDNS 不生效，会自动并发扫描本地网段通过 SSH 试探找到虚拟机。换网络环境（办公室/家里）无需修改脚本。

> ⚠️ **虚拟机也不需要手动启动**。执行 `vpn-on` 时会自动通过 `vmrun start nogui` 无界面启动虚拟机，等待 SSH 就绪后继续配置。

### 5.4 配置快捷命令

```bash
mkdir -p ~/bin
ln -sf /path/to/pptp/vpn-intranet-on.sh ~/bin/vpn-on
ln -sf /path/to/pptp/vpn-intranet-off.sh ~/bin/vpn-off
echo 'export PATH="$HOME/bin:$PATH"' >> ~/.zshrc
source ~/.zshrc
```

---

## 日常使用

```bash
vpn-on    # 开启：自动启动 VM + PPTP 连接 + NAT + 内网路由
vpn-off   # 关闭：断开 PPTP + 清空规则 + 删除路由 + 可选挂起 VM
```

可在任意目录下执行。

开启后：
- `10.x.x.x` 流量 → 虚拟机 → PPTP → VPN 内网
- 其他流量 → 正常网络（不受影响）
- SourceTree、浏览器、终端均可访问 VPN 内网资源

> 如果 PPTP 自动连接失败，在虚拟机控制台手动执行 `sudo pon vpn-connection`，连上后再运行 `vpn-on`。

> `vpn-on` 会自动启动虚拟机（无界面模式），无需手动打开 VMware。`vpn-off` 关闭后会询问是否挂起虚拟机以节省资源。

---

## 关键技术细节

### 为什么用桥接模式？

VMware NAT 模式不支持 GRE 协议转发，而 PPTP 依赖 GRE 建立数据隧道。桥接模式下虚拟机直接使用 Mac 的物理网卡，GRE 协议正常通信。

### mDNS 自动发现

虚拟机安装 `avahi-daemon` 后，Mac 可通过 `your_vm_hostname.local` 解析虚拟机 IP，换网络环境自动适配，无需手动修改 IP。

### MTU 和 MSS 钳制

PPTP 隧道的 MTU 比以太网小，大包在隧道中可能被分片丢弃，导致：
- 图片加载一半中断
- git 连接被重置

脚本中已处理：
- 降低 ppp0 的 MTU 到 1400
- 通过 iptables TCPMSS 自动钳制 TCP MSS

---

## 常见问题排查

| 问题 | 解决方法 |
|------|----------|
| 虚拟机启动卡在 EFI | VMware 设置中改固件为传统 BIOS (Legacy) |
| PPTP 连接超时 | 确认网络模式是桥接，NAT 模式 GRE 不通 |
| `LCP: timeout sending Config-Requests` | GRE 协议被阻断，切换桥接模式 |
| 图片加载不完整 | 脚本已处理 MTU/MSS，确认脚本为最新版本 |
| git 连接被重置 | 同上，MSS 钳制问题 |
| PPTP 自动连接失败 | 在虚拟机控制台手动 `sudo pon vpn-connection` |
| SourceTree 无法访问内网 | 确认 `vpn-on` 已执行，路由存在 |
| 找不到虚拟机 IP | 确认虚拟机已安装 `avahi-daemon`，或手动在配置区添加 VM_IP |
| 虚拟机无法自动启动 | 确认 VMware Fusion Pro 已安装且 `vmrun` 可用，检查 VM_VMX 路径是否正确 |

---

## 注意事项

1. **虚拟机无需手动启动** — `vpn-on` 自动通过 `vmrun start nogui` 启动，`vpn-off` 可选挂起
2. **PPTP 断开后需重新运行脚本** — `vpn-on` 会自动重连
3. **换网络环境无需改脚本** — 虚拟机 IP 通过 mDNS 自动发现，办公室/家里通用
4. **只代理内网** — `10.0.0.0/8` 走 VPN，其他流量正常，不影响日常上网
