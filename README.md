# CF + sing-box + 伪装网页的高速 VLESS 节点

一个容器搞定：**sing-box（VLESS + WebSocket）藏在一个正经网站后面，前面再套 Cloudflare CDN**。

- 打开域名看到的是一个流浪狗救助站网页（伪装网页），不知道秘密路径的人看不出任何异常；
- 只有带对路径的 WebSocket 请求才会被转给 sing-box；
- 流量走 Cloudflare 边缘，客户端还可以填「优选 IP」进一步提速；
- UUID、路径、端口全部用环境变量配置，不写死在代码里。

> ⚠️ **开源免费声明**：本项目开源免费发布，**仅供学习、练习与参考，严禁任何商业使用**（包括但不限于收费部署、打包售卖、作为付费服务的一部分、商用引流）。详见 [LICENSE](LICENSE)。

## 工作原理

```
客户端 ──TLS──▶ Cloudflare（橙云代理）──▶ 容器 :3000（Caddy）
                                              ├─ 普通路径 → 伪装站（流浪狗救助主题静态站）
                                              └─ $WS_PATH → 反代到 sing-box (127.0.0.1:10000)
                                                              VLESS + WS 出站直连
```

## 与上游项目的区别

本项目基于 [KJGX66F/singbox-cf-node](https://github.com/KJGX66F/singbox-cf-node) 改进，保持相同的轻量架构（Caddy + sing-box，无 Node.js），主要新增：

| 能力 | 上游 KJGX66F | 本项目 |
|---|---|---|
| Cloudflare 优选地址 | 需要手动把链接里的地址改成优选 IP | 内置 `CFIP`/`CFPORT`，默认 `saas.sin.fan:443`，订阅链接自动使用 |
| early data | 链接不带 `ed` 参数 | WebSocket 路径自动附加 `?ed=2560`，xray/v2rayN 客户端首包少一个 RTT |
| Argo 隧道 | 不支持 | 默认 `ARGO=true` 走 quick tunnel；`ARGO_DOMAIN` + `ARGO_AUTH` 用固定隧道；`ARGO=false` 走平台域名直连 |
| 只读根文件系统 | 配置/站点写死 `/etc/sing-box`、`/srv/site`，在 Deplexo 等平台启动失败 | `DATA_DIR=/tmp` 一个变量迁移配置和站点，伪装站自动复制过去 |
| 软件版本 | sing-box v1.14.4、Alpine 3.20 | sing-box v1.14.9、Alpine 3.25，并内置 cloudflared |
| 配置校验 | 仅校验 UUID | 额外清洗 `WS_PATH`；与 `/<UUID>` 冲突时启动警告 |
| 内存占用 | 未标注 | 实测直连约 23.2MB，开启 Argo 约 31.8MB（增量约 8.6MB） |

**适合场景对比**：

- 上游适合：已有托管在 Cloudflare 上的域名、只需要单一直连入口的场景
- 本项目额外覆盖：① 平台域名不在 Cloudflare 上（如 Fly.io）但想用 CF 优选 → 开 Argo 生成 CF 入口；② 只读文件系统的 PaaS（如 Deplexo）→ `DATA_DIR=/tmp`；③ 不想用 Cloudflare 时 `ARGO=false` 直连平台域名

## 环境变量

| 变量 | 必填 | 默认 | 说明 |
|---|---|---|---|
| `UUID` | ✅ | 无 | 节点 UUID，自己生成一个（`cat /proc/sys/kernel/random/uuid`） |
| `WS_PATH` | | `/ray` | 秘密路径，**务必改**成别人猜不到的，如 `/a8f3-media-stream` |
| `PORT` | | `3000` | 容器对外端口（平台要求多少就填多少） |
| `DATA_DIR` | | 空 | 可选。根文件系统只读时（如 Deplexo）设为 `/tmp`，配置写到 `/tmp/sing-box/config.json`、站点写到 `/tmp/site`；不设则沿用 `/etc/sing-box` 和 `/srv/site` |
| `CFIP` | | `saas.sin.fan` | 订阅链接里的 `server` 地址，默认 Cloudflare 优选地址；填优选 IP 或域名即可。设为空字符串可禁用（直连 host）；`sni`/`host` 仍用应用/Argo 域名 |
| `CFPORT` | | `443` | 可选。配合 `CFIP` 使用的端口 |
| `ARGO` | | `true` | 是否启用 Cloudflare Argo 隧道，默认启用；设为 `false` 则不启动 cloudflared，走平台域名直连 |
| `ARGO_DOMAIN` | | 空 | 可选。固定隧道的公网域名（使用 `ARGO_AUTH` 时必须设置） |
| `ARGO_AUTH` | | 空 | 可选。固定隧道的 Token；设置后走 token 隧道，不设则 `ARGO=true` 走 quick tunnel（随机 `*.trycloudflare.com` 域名） |

> 三种用法：① 默认 `ARGO=true`：quick tunnel 自动生成 `*.trycloudflare.com` 入口，配合 `CFIP=saas.sin.fan` 即可优选；② 固定隧道：`ARGO=true` + `ARGO_DOMAIN` + `ARGO_AUTH`；③ 平台域名本身在 Cloudflare 上（如 Deplexo）：设 `ARGO=false` + `CFIP=saas.sin.fan`，不用 Argo；不想用 CFIP 就 `ARGO=false` 且不设 `CFIP`，直连平台域名。
>
> quick tunnel 每次重启域名都会变，建议用固定隧道；启用 Argo 时 cloudflared 作为第三个进程运行，内存会比直连模式高一些。

> 订阅链接的 WebSocket 路径会自动附加 `?ed=2560`（early data，xray / v2rayN 系客户端支持）。sing-box 系客户端不解析该参数，需要在客户端里去掉 `?ed=2560`。
>
> `WS_PATH` 不要设成 `/<UUID>`，否则会和订阅页面路径冲突：浏览器打开 `/<UUID>` 会被当成 WebSocket 请求反代给 sing-box，页面无法显示。

## 内存占用

在 Deplexo 免费实例（128MB 内存）上的实测常驻内存（各进程 RSS 合计）：

| 模式 | 进程 | 内存 |
|---|---|---|
| `ARGO=false`（直连） | Caddy + sing-box | 约 **23.2MB** |
| `ARGO=true`（Argo quick tunnel） | Caddy + sing-box + cloudflared | 约 **31.8MB** |

Argo 隧道带来的增量约 **8.6MB**，在 128MB 的免费实例上余量充足。实际数值会随平台、连接数和运行时间略有波动。

## 部署方式一：Docker 镜像（平台选「Deploy a Docker image」）

镜像用你自己的——本仓库自带 GitHub Actions 工作流，Fork 后自动打包到**你自己的** GHCR，全程不用装 Docker：

1. 把本仓库 **Fork** 到你的 GitHub 账号；
2. 打开你 Fork 的 **Actions** 页，点一次启用工作流（Fork 的仓库默认禁用 Actions，必须手动开一次）；
3. 选 **Build Docker image → Run workflow**（或随便推送一次提交），等它跑绿；
4. 镜像生成在 `ghcr.io/<你的用户名>/singbox-cf-node:latest`；再到 **Packages** 里把这个包的可见性改为 **Public**（部署平台免密拉取需要）；
5. 在部署平台创建应用时填**你自己的**镜像地址，设置环境变量 `UUID`、`WS_PATH`、`PORT`。

（也可以本地 `docker build` 后推到任意公共仓库，效果一样。）
3. 记下平台给应用分配的公网地址。

本地自检：

```bash
cp .env.example .env   # 填好 UUID
docker compose up -d
curl -I http://127.0.0.1:3000/        # 200，伪装站
```

## 部署方式二：上传源码（平台选 Upload / Compose）

把本仓库文件（Dockerfile、Caddyfile、entrypoint.sh、site/、docker-compose.yml）打包上传，平台会按 Dockerfile 构建；同样设置好三个环境变量即可。

## Cloudflare 设置（关键）

1. 域名托管到 Cloudflare，给节点加一条 DNS 记录（如 `node.example.com`）指向平台给的公网地址，**开启橙云代理**。
2. SSL/TLS 模式：
   - 平台只给 HTTP 入口 → 用 **Flexible**（CF 到源站走 HTTP，先跑通）；
   - 平台给源站配了证书 → 用 **Full (Strict)**（更推荐）。
3. 确认所选套餐支持 WebSocket（免费版支持，无需额外设置）。

## 获取节点链接（推荐：取链接页面）

部署成功后，用浏览器打开（后缀就是你的 UUID，它本来就是节点的钥匙，不用再多记一个）：

```
https://<你的地址>/<你的 UUID>
```

页面会自动拼好完整的节点链接，点 **Copy link**，再到客户端里选「从剪贴板导入」即可，不用再手工拼参数。**不要把这个页面地址发给任何人、不要让它出现在截图和视频里**——打开它的人就能拿到完整链接。

手工拼链接（备用）：

```
vless://<UUID>@<你的域名>:443?encryption=none&security=tls&sni=<你的域名>&type=ws&host=<你的域名>&path=<WS_PATH 的 URL 编码>#CF-Singbox
```

例：WS_PATH 为 `/a8f3-media-stream` 时 path 填 `%2Fa8f3-media-stream`。

**优选加速**：把链接里的地址换成 Cloudflare 优选 IP（域名仍填在 sni/host 里），是这套方案常见的提速手法；稳定性因地区和运营商而异，建议与直连域名各存一条对比实测。

## 安全与边界

- `UUID` 和 `WS_PATH` 就是全部凭证，泄露等于节点公开；
- 伪装网页只是「看起来正常」，不提供额外的加密强度；真正的保密来自 TLS + UUID；
- 请遵守部署平台的服务条款，本项目仅供个人学习与自用；
- 免费平台的流量/请求额度各不相同，注意控制台的用量提醒。

## 文件清单

| 文件 | 作用 |
|---|---|
| `Dockerfile` | 单容器镜像：Caddy（前门）+ sing-box（内核） |
| `.github/workflows/` | 打包工作流：Fork 后经 Actions 构建镜像并推到你自己的 GHCR |
| `Caddyfile` | 伪装站 + WS 路径反代规则 |
| `entrypoint.sh` | 按环境变量生成 sing-box 配置、取链接页面，并拉起两个进程 |
| `sub-template.html` | 取链接页面的模板（运行时按 UUID/路径渲染到秘密后缀下） |
| `site/` | 伪装网页（可换成你自己的静态站） |
| `docker-compose.yml` | 本地/Compose 部署 |
