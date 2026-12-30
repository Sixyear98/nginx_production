# Nginx 多节点反向代理

Docker Compose 包含两个业务 Nginx 节点和一个独立的 Nginx UI 服务。客户端由外部四层负载均衡器分配到业务节点，HTTPS 和 WSS 的 TLS 握手在业务节点完成。两台业务容器同机运行可测试节点切换，生产环境请将业务节点分布在独立主机上。

## 端口分配

| 服务         | 用途          | 宿主机入口            | 容器监听端口  | `.env` 变量             |
| ---------- | ----------- | ---------------- | ------- | --------------------- |
| `nginx_01` | HTTP / WS   | `127.0.0.1:3864` | `39640` | `NGINX_01_HTTP_PORT`  |
| `nginx_01` | HTTPS / WSS | `127.0.0.1:3865` | `39641` | `NGINX_01_HTTPS_PORT` |
| `nginx_01` | 原始 TCP      | `127.0.0.1:3866` | `39642` | `NGINX_01_TCP_PORT`   |
| `nginx_02` | HTTP / WS   | `127.0.0.1:3964` | `39640` | `NGINX_02_HTTP_PORT`  |
| `nginx_02` | HTTPS / WSS | `127.0.0.1:3965` | `39641` | `NGINX_02_HTTPS_PORT` |
| `nginx_02` | 原始 TCP      | `127.0.0.1:3966` | `39642` | `NGINX_02_TCP_PORT`   |
| `nginx_ui` | 管理面板        | `127.0.0.1:9180` | `9180`  | `NGINX_UI_PORT`       |

表中是 `.env` 的默认映射。客户端连接宿主机入口。两个业务节点各自将宿主机端口映射到容器的 `39640`、`39641` 和 `39642`。HTTP 和 HTTPS 的普通请求进入 HTTP 池，`/ws` 与 `/ws/…` 进入 WebSocket 池。调整后端和负载策略时，参考[配置与负载均衡操作手册](docs/operations.md)。

部署到其他主机时，可用以下命令核对容器的端口占用，再按实际情况调整 `.env`。
```bash
docker ps --format "table {{.Names}}\t{{.Ports}}"
```

## 配置文件说明

| 路径 | 配置内容 | 什么时候修改 |
| --- | --- | --- |
| `docker-compose.yaml` | 三个服务的镜像、端口发布、挂载、健康检查、网络和持久化卷，并从 `.env` 生成 Nginx 配置片段。 | 调整容器版本、资源、服务布局或后端条目数量。 |
| `.env` | 宿主机绑定与映射、容器监听、健康检查地址、后端地址和端口、面板地址与证书目录。 | 修改项目的 IP、端口、后端参数或证书目录时。 |
| `scripts/nginx.bat`、`scripts/nginx.sh` | Windows 和 Linux 运维入口，支持配置校验、启动、重建、重载、状态和日志等操作。 | 执行日常运维时，见[运维脚本](#运维脚本)。 |
| `nginx/nginx.conf` | 工作进程数、每个 worker 的连接上限、平滑关闭等待时间、TLS 版本、JSON 日志和子配置加载。 | 调整连接容量、全局 TLS 或日志格式时。 |
| `nginx/http.d/10-upstreams.conf` | `http_backend` 和 `websocket_backend` 分别定义普通 HTTP/HTTPS 和 WS/WSS 的后端池。两池默认使用 `least_conn`。 | 切换 HTTP 或 WebSocket 负载均衡策略时。后端地址、端口和参数在 `.env` 中修改。 |
| `nginx/http.d/20-site.conf` | 业务域名、HTTP/HTTPS 监听、HTTP/2、证书、请求大小、代理超时和转发头。`/ws` 或 `/ws/…` 进入 WebSocket 池，其余业务路径进入 HTTP 池。 | 部署新域名、调整 WebSocket 路径、替换容器内证书路径或修改站点转发规则时。 |
| `nginx/stream.d/10-tcp.conf` | 原始 TCP 监听、`tcp_backend` 后端池、转发超时和重试次数。默认使用 `least_conn`。 | 修改 TCP 策略或连接超时时。监听和后端地址在 `.env` 中修改。 |
| `nginx/snippets/healthz.conf` | 定义 `/healthz`，直接返回 `200` 和 `ok`，供容器与负载均衡器检查 Nginx 是否响应。 | 需要调整探针路径或响应时，同时更新 Compose 与外部负载均衡器探针。 |
| `nginx/conf.d/` | 附加 HTTP 配置。启用 Nginx UI 的连接统计后，面板会在此生成 `stub_status_nginx-ui.conf`。 | 用面板开关管理统计配置。业务站点配置使用 `http.d/` 或「站点」菜单。 |
| `nginx/sites-available/`、`nginx/sites-enabled/` | Nginx UI「站点」菜单保存 HTTP 站点，并通过启用目录把选中的站点纳入加载。 | 用面板新增、启用或停用站点时。 |
| `nginx/streams-available/`、`nginx/streams-enabled/` | Nginx UI「Streams」菜单保存 TCP/UDP 配置，并通过启用目录把选中的转发项纳入加载。 | 用面板新增、启用或停用 TCP/UDP 转发项时。 |
| `nginx-ui/nginx-ui.conf` | 仅由 `nginx_ui` 加载。代理管理请求和 WebSocket 升级，代理监听与应用地址由 `.env` 提供。 | 调整面板代理的上传大小、超时或转发规则时。浏览器访问端口用 `NGINX_UI_PORT` 调整。 |
| `tls/fullchain.pem`、`tls/privkey.pem` | 业务 HTTPS/WSS 的完整证书链和对应私钥。Compose 以只读方式挂载到 `/etc/nginx/tls`。 | 首次部署或证书续期时。替换后按滚动步骤重载业务节点。 |

### Compose 配置项

| 配置 | 用途 |
| --- | --- |
| `x-nginx-proxy` | 两个业务服务共用镜像、只读配置、文件描述符限制、日志设置和健康检查。每个服务单独配置 `ports`。 |
| `ports` | `host_ip` 和 `published` 指定宿主机 IP 和端口，`target` 使用与 Nginx `listen` 相同的容器端口变量。 |
| `volumes` | 两个业务节点只读加载 `nginx/`，面板可写入同一目录。`nginx_ui_data` 保存面板账号、设置与节点数据。 |
| `restart`、`stop_signal`、`stop_grace_period` | 控制异常退出后的重启和停止流程。业务服务通过 `SIGQUIT` 平滑退出，Docker 最多等待 45 秒。 |
| `healthcheck` | 业务服务检查自己的 `/healthz`。面板检查内部管理入口。探针地址与端口取自 `.env`。 |
| `configs` | Compose 从 `.env` 生成 `listen`、上游 `server` 和面板代理指令，并挂载到 `/etc/nginx-env/`。业务和面板配置通过 `include` 加载。 |
| `ulimits`、`logging` | 业务节点每个进程的文件描述符软硬上限均为 `65535`。Docker 的 `local` 日志驱动按 `20m` 和 `5` 个文件设置轮转。 |
| `networks.management` | 给面板单独的 Docker 网络，与业务节点所在的默认网络隔离。 |
| `nginx_ui.environment` | `NGINX_UI_SERVER_HOST`、`NGINX_UI_SERVER_PORT` 设置面板应用的内部监听。`NGINX_UI_AUTH_TRUSTED_PROXIES` 信任容器内的回环代理。`NGINX_UI_PRESERVE_BUNDLED_CONF` 禁止镜像同步其自带的代理配置，`NGINX_UI_IGNORE_DOCKER_SOCKET` 关闭 Docker socket 集成。 |

### `.env` 变量

| 变量                    | 默认值                | 作用                                                                   |
| --------------------- | ------------------ | -------------------------------------------------------------------- |
| `NGINX_BIND_IP` | `127.0.0.1` | 两个业务节点共用的宿主机绑定地址。可设置生产网卡的 IP，或用 `0.0.0.0` 绑定全部 IPv4 接口。 |
| `NGINX_01_BIND_IP`    | 沿用 `NGINX_BIND_IP` | 单独指定节点 `nginx_01` 的宿主机绑定地址。 |
| `NGINX_01_HTTP_PORT`  | `3864`               | 节点 `nginx_01` 的宿主机 HTTP/WS 端口，映射到容器的 `39640`。 |
| `NGINX_01_HTTPS_PORT` | `3865`              | 节点 `nginx_01` 的宿主机 HTTPS/WSS 端口，映射到容器的 `39641`。 |
| `NGINX_01_TCP_PORT`   | `3866`            | 节点 `nginx_01` 的宿主机原始 TCP 端口，映射到容器的 `39642`。 |
| `NGINX_02_BIND_IP`    | 沿用 `NGINX_BIND_IP` | 单独指定节点 `nginx_02` 的宿主机绑定地址。                                          |
| `NGINX_02_HTTP_PORT`  | `3964`             | 节点 `nginx_02` 的宿主机 HTTP/WS 端口，映射到容器的 `39640`。                           |
| `NGINX_02_HTTPS_PORT` | `3965`             | 节点 `nginx_02` 的宿主机 HTTPS/WSS 端口，映射到容器的 `39641`。                        |
| `NGINX_02_TCP_PORT`   | `3966`             | 节点 `nginx_02` 的宿主机原始 TCP 端口，映射到容器的 `39642`。                           |
| `NGINX_UI_BIND_IP`    | `127.0.0.1`        | 面板的宿主机绑定地址。通过管理 VPN 访问时可填 VPN 接口地址。                                  |
| `NGINX_UI_PORT`       | `9180`             | 面板的宿主机访问端口，映射到容器内代理的 `9180`。                                         |
| `NGINX_CONTAINER_LISTEN_IP` | `0.0.0.0` | 两个业务容器及面板内置 Nginx 的业务监听地址。需能接收容器端口映射与探针流量。 |
| `NGINX_CONTAINER_HTTP_PORT`、`NGINX_CONTAINER_HTTPS_PORT`、`NGINX_CONTAINER_TCP_PORT` | `39640`、`39641`、`39642` | 两个业务节点共用的容器内端口。Compose 的映射目标与 Nginx 的监听使用同一变量。 |
| `NGINX_HEALTHCHECK_HOST` | `127.0.0.1` | 业务 HTTP 探针使用的容器内地址，探针端口取自 `NGINX_CONTAINER_HTTP_PORT`。 |
| `NGINX_HTTP_BACKEND_01`、`NGINX_HTTP_BACKEND_02` | `192.0.2.11:8080`、`192.0.2.12:8080` | HTTP/HTTPS 后端地址和端口。 |
| `NGINX_WS_BACKEND_01`、`NGINX_WS_BACKEND_02` | `192.0.2.11:8081`、`192.0.2.12:8081` | WebSocket/WSS 后端地址和端口。 |
| `NGINX_TCP_BACKEND_01`、`NGINX_TCP_BACKEND_02` | `192.0.2.21:9100`、`192.0.2.22:9100` | 原始 TCP 后端地址和端口。 |
| 后端变量加 `_PARAMS` 后缀 | `max_fails=2 fail_timeout=10s` | 可选的 Nginx `server` 参数。使用 `weight` 设置权重，使用 `backup` 或 `down` 设置备用或停用。 |
| `NGINX_UI_PROXY_LISTEN_IP`、`NGINX_UI_PROXY_PORT` | `0.0.0.0`、`9180` | 面板内置 Nginx 代理的容器内监听。代理端口应与业务监听和面板应用端口错开。 |
| `NGINX_UI_HEALTHCHECK_HOST` | `127.0.0.1` | 面板探针使用的容器内地址，端口取自 `NGINX_UI_PROXY_PORT`。 |
| `NGINX_UI_SERVER_HOST`、`NGINX_UI_SERVER_PORT` | `127.0.0.1`、`9080` | 面板应用的容器内监听和管理代理的转发目标。 |
| `NGINX_UI_AUTH_TRUSTED_PROXIES` | `127.0.0.1` | 面板信任的代理来源地址。 |
| `NGINX_TLS_DIR` | `./tls/local-test` | 本机证书目录，包含 `fullchain.pem` 和 `privkey.pem`。相对路径以项目目录为准，生产部署需填正式证书目录。 |

表中是仓库内 `.env` 的值。生产环境可复制完整文件并通过 `docker compose --env-file <路径> ...` 使用独立配置。明确导出的同名环境变量优先于该文件。

仅修改某服务的宿主机绑定地址或发布端口时，运行 `docker compose up -d --wait <服务名>`。修改后端、容器内监听或代理地址时，需重新创建所有加载相应片段的服务，见[应用地址和端口变更](docs/operations.md#应用地址和端口变更)。修改负载策略、其他 `nginx/` 配置或更新挂载目录内的证书时，按[滚动更新步骤](#滚动更新和日志)校验并重载。

旧部署的 `NGINX_HTTP_PORT`、`NGINX_HTTPS_PORT` 和 `NGINX_TCP_PORT` 仍可为 `nginx_01` 提供端口。对应的 `NGINX_01_*` 变量有值时优先使用新变量。

### 修改 `nginx_01` 宿主机端口

在项目的 `.env` 按需设置以下变量。示例使用 `nginx_01` 的默认宿主机端口。容器内分别监听 `39640`、`39641` 和 `39642`。

```dotenv
NGINX_01_BIND_IP=127.0.0.1
NGINX_01_HTTP_PORT=3864
NGINX_01_HTTPS_PORT=3865
NGINX_01_TCP_PORT=3866
```

保存后校验并应用到 `nginx_01`。`docker compose ps nginx_01` 的 `PORTS` 列会显示该节点的宿主机端口映射。

```bash
docker compose config -q
docker compose up -d --wait nginx_01
docker compose ps nginx_01
```

`nginx_02` 使用相同的操作，将变量前缀改为 `NGINX_02_`，命令中的服务名改为 `nginx_02`。

## 运维脚本

在安装 Docker Compose 的宿主机上运行 [Windows 脚本](scripts/nginx.bat)或 [Linux 脚本](scripts/nginx.sh)。两者使用相同的子命令，可从任意工作目录调用。以下命令假设终端位于项目目录。

| 子命令 | 操作 |
| --- | --- |
| `check [服务]` | 运行 `docker compose config -q`，并在临时容器内执行 `nginx -t`。省略服务名时校验三个服务。 |
| `up [服务]` | 先校验，再后台启动并等待健康检查通过，最后显示状态。省略服务名时启动全部服务。 |
| `recreate <服务>` | 先校验，再用当前 `.env` 强制重建一个服务，等待健康检查并显示状态。修改后端、容器监听等配置后使用。 |
| `reload <服务>` | 在已运行的容器内先执行 `nginx -t`，再平滑重载 Nginx。修改挂载中的策略、站点或证书后使用。 |
| `restart <服务>` | 重启指定服务，继续使用现有容器设置。 |
| `status [服务]`、`logs [服务]` | 查看容器状态（含已停止的容器），或查看每个所选服务最近 100 行日志。 |
| `install-secret` | 在本机终端读取 Nginx UI 首次安装密钥。 |
| `migrate` | 从旧单服务配置迁移，校验后启动服务并移除同一项目中的旧容器。参见[迁移步骤](#从原单服务-compose-迁移)。 |
| `help` | 显示帮助。 |

可用服务名为 `nginx_01`、`nginx_02` 和 `nginx_ui`。Windows PowerShell 示例。

```powershell
.\scripts\nginx.bat up
.\scripts\nginx.bat recreate nginx_01
.\scripts\nginx.bat reload nginx_02
.\scripts\nginx.bat logs nginx_ui
```

Linux 示例。

```sh
sh scripts/nginx.sh up
sh scripts/nginx.sh recreate nginx_01
sh scripts/nginx.sh reload nginx_02
sh scripts/nginx.sh logs nginx_ui
```

脚本默认读取项目根目录的 `.env`。指定独立文件时，设置 `NGINX_ENV_FILE`，相对路径以项目根目录为准。例如 PowerShell 使用 `$env:NGINX_ENV_FILE = '.env.production'`，Linux 可运行 `NGINX_ENV_FILE=.env.production sh scripts/nginx.sh check`。

## 配置并启动

需要支持 `configs.content` 的 Docker Compose 2.23.1 或更高版本，可用 `docker compose version` 查看。 从旧配置升级时，按操作手册重新创建现有服务，使容器挂载新增的配置片段。

1. 在 `nginx/http.d/20-site.conf` 把 `app.example.com` 改成实际域名，并按应用路径调整 WebSocket 路由。
2. 在 `.env` 替换 `NGINX_HTTP_BACKEND_*`、`NGINX_WS_BACKEND_*`、`NGINX_TCP_BACKEND_*` 的示例地址。后端应能从两个业务节点访问。HTTP 和 WebSocket 使用同一个应用端口时，两个池可配置相同地址。
3. 将业务域名的 `fullchain.pem` 和 `privkey.pem` 放到 `.env` 的 `NGINX_TLS_DIR` 所指目录，限制私钥访问权限。证书使用符号链接时，目标也须在容器挂载内可访问。
4. 运行 `up` 脚本启动并检查全部服务。使用 Docker Compose 直接执行时，在包含 `docker-compose.yaml` 的目录里逐条运行以下命令。

   ```bash
   docker compose config -q
   docker compose run --rm --no-deps -T --entrypoint nginx nginx_01 -t
   docker compose run --rm --no-deps -T --entrypoint nginx nginx_02 -t
   docker compose up -d --wait
   docker compose ps
   ```

   | 命令 | 用途和通过标志 |
   | --- | --- |
   | `docker compose config -q` | 校验 Compose 文件和变量替换后的配置。通过时通常没有输出。 |
   | `docker compose run --rm --no-deps -T --entrypoint nginx nginx_01 -t` | 在临时容器中使用 `nginx_01` 的镜像和挂载执行 `nginx -t`，验证语法并检查配置引用的文件能否打开。将服务名换成 `nginx_02` 校验第二节点。临时容器退出后由 `--rm` 删除，`--no-deps` 跳过依赖，`-T` 关闭终端分配。 |
   | `docker compose up -d --wait` | 在后台启动服务，并等待各容器的健康检查通过。业务节点检查 `/healthz`，面板检查它自己的入口。 |
   | `docker compose ps` | 检查三项服务是否为 `healthy`，并核对 `PORTS`。 |

   启动失败时，可用脚本的 `status` 和 `logs` 查看退出状态及启动日志。端口已占用时，按[端口分配表](#端口分配)查找对应的 `.env` 变量，并改成该主机的空闲端口。

5. 生产环境的四层负载均衡器可按业务需要监听 TCP `80`、`443` 和 `9000`，并转发到[端口分配表](#端口分配)中的各业务实例**宿主机端口**。将 DNS 指向负载均衡入口。可在每台主机重复部署整套服务，也可在两台主机分别执行 `docker compose up -d --wait nginx_01 nginx_ui` 和 `docker compose up -d --wait nginx_02 nginx_ui`。如果主机仅部署第二节点，可将它的宿主机端口配置为标准端口。用防火墙或安全组限制业务端口仅接受负载均衡器及探针流量。

### 从原单服务 Compose 迁移

备份 `nginx/`、证书和 `nginx_ui_data` 卷。在生产负载均衡上摘流宿主机后，在**相同的项目目录和 Compose 项目名**下执行以下命令。旧的 `nginx` 服务需要释放宿主机端口，原面板的账号及设置继续使用同一个卷。可执行 `migrate` 脚本完成校验、迁移和状态查询。各项健康检查通过后再恢复流量。

```bash
docker compose up -d --wait --remove-orphans
docker compose ps
```

## Nginx UI 管理面板

### 初始化

1. 首次启动后，使用脚本的 `install-secret` 命令或下方的 Compose 命令读取一次性安装密钥。

   ```bash
   docker compose exec -T nginx_ui cat /etc/nginx-ui/.install_secret
   ```

2. 本机浏览器访问 `http://127.0.0.1:9180/`。若服务在远程 Linux 主机，先在运维电脑建立 SSH 隧道。

   ```bash
   ssh -N -L 9180:127.0.0.1:9180 ops@nginx-node-a
   ```

3. 在向导中填写密钥、创建管理员账号并完成首次登录的 MFA 注册。初始设置窗口为启动后的 10 分钟。若未初始化且已超时，执行脚本的 `restart nginx_ui` 后读取新密钥。如已初始化，可直接登录。调整面板端口使用 `NGINX_UI_PORT`。

### 编辑、校验与发布

面板和两个业务节点使用同一个宿主机 `nginx/` 目录。面板可以写入，业务节点以只读方式加载。用面板的「配置文件」修改全局设置、站点或池的均衡策略，用「站点」及「Streams」菜单启用的新配置会写入 `sites-enabled/` 和 `streams-enabled/`。修改现有端口和后端地址时使用 `.env`。新增监听时需同步更新 Compose 端口发布和负载均衡器。

面板的校验和重载按钮作用于 `nginx_ui` 内置 Nginx。保存后要把配置加载到两个业务进程，按[滚动更新步骤](#滚动更新和日志)分别校验并重载 `nginx_01` 和 `nginx_02`。面板的仪表盘也显示内置进程的状态。业务容器的状态和日志用 `docker compose ps` 及 `docker compose logs` 查看。

需要从主面板编辑其他宿主机的配置时，让主面板通过管理 VPN 访问对方的 `nginx_ui` 入口。远程主机可把 `NGINX_UI_BIND_IP` 设为 VPN 地址，并通过防火墙限定管理来源。在对方的「设置 → 节点」获取 Node Secret，在主面板的「节点 → 新增」填写该面板的地址和 Node Secret。远程配置保存后，在对应宿主机重载其业务服务。

## 验收

HTTP 探针请求每个业务节点的 `/healthz`。HTTPS 探针使用相同的路径，SNI 和 Host 设为实际域名。TCP 探针检查业务端口可建立连接。通过负载均衡入口访问实际 HTTP/HTTPS 业务路径、发送一条 WebSocket 应用消息，并用 TCP 客户端测试对应业务协议。

摘流其中一个节点后，确认新连接可经其余节点访问。节点故障时，已建立的 WebSocket 和 TCP 连接需要客户端重连。WebSocket 默认允许上游连续 1 小时无数据，TCP 默认空闲 5 分钟，应用心跳需短于链路中最短的空闲超时。

HTTP 的 `X-Forwarded-For` 使用 Nginx 所见的连接源地址。如果负载均衡改写源地址，需在入口和 Nginx 两端配套配置 PROXY protocol，并限定可信来源。原始 TCP 后端默认看到 Nginx 的连接源地址。

## 滚动更新和日志

在负载均衡上摘除当前业务节点，按业务需要排空长连接。用脚本的 `reload nginx_01` 先校验再平滑重载，或逐条执行以下命令。

```bash
docker compose exec -T nginx_01 nginx -t &&
docker compose exec -T nginx_01 nginx -s reload
docker compose logs --tail=50 nginx_01
```

验收并恢复第一节点流量后，把示例中的服务名改为 `nginx_02`，对第二节点重复操作。更新证书后也需重载对应进程。旧 worker 最多等待 30 秒，随后仍存活的连接将被关闭。WebSocket 和 TCP 的 JSON 日志在会话结束时写入。
