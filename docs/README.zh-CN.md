# macikev2 中文指南

macikev2 可以把一台 Mac 配置成局域网 IKEv2/IPsec 服务器，使用
strongSwan 和 EAP-MSCHAPv2 认证。客户端可以访问局域网，并跟随 Mac 当前的
Shadowrocket 增强模式或 Tailscale Exit Node 出口。

## 安装

```sh
./bin/macikev2 install
```

如果当前 Mac 已安装本项目早期的 `ikev2-local` 脚本，新安装器会沿用原 CA、
服务器证书和账户，不需要客户端重新安装证书或修改密码。

安装过程会显示检测到的局域网地址、VPN 地址池、DNS 和 Remote ID，并在写入
系统配置前要求确认。完成后会输出初始账户和随机密码。

导出客户端 CA：

```sh
macikev2 export-ca
```

客户端选择 **IKEv2/IPSec MSCHAPv2**：

- 服务器：安装时显示的 Mac 局域网地址
- IPSec 标识符 / Remote ID：默认 `vpn.home.arpa`
- CA：导出的 `macikev2-ca.cer`
- IPSec 服务器证书：留空或自动获取
- 用户名和密码：安装时输出的账户

## 常用命令

```sh
macikev2 status              # 查看在线设备和连接状态
macikev2 status --json       # 机器可读状态
macikev2 doctor              # 自动诊断
macikev2 users list          # 查看用户和在线租约
macikev2 users add alice     # 添加用户并生成密码
macikev2 users passwd alice  # 修改密码
macikev2 users remove alice  # 删除用户
macikev2 logs -f             # 实时日志
macikev2 refresh             # 立即刷新出口和 NAT
macikev2 restart             # 重启服务
```

路由刷新会把 VPN 客户端 TCP MSS 限制为 1360，避免 IKEv2 再经过
Shadowrocket/Tailscale 时发生大包分片、网页卡住或速度异常。

## 切换出口

Shadowrocket 和 Tailscale Exit Node 不要同时控制默认路由：

1. 使用 Shadowrocket 时，关闭 Tailscale Exit Node，再开启增强模式。
2. 使用 Tailscale 时，关闭 Shadowrocket 增强模式，再选择 Exit Node。
3. 自动刷新最长约 30 秒，也可以运行 `sudo macikev2 refresh`。

## 卸载

```sh
macikev2 uninstall
```

卸载会删除本项目创建的服务、用户、私钥、证书和 PF 规则，并恢复安装前的
IPv4 转发设置。Homebrew 和 strongSwan 软件包不会被删除。
