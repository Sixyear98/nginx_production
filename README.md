# Nginx 多节点反向代理

同一份配置部署到两台或更多 Linux 主机，每台通过 Docker Compose 运行一个 Nginx 和对应的 Nginx UI 管理面板。客户端访问高可用的四层负载均衡入口，入口按端口把连接分配到各节点。HTTPS 和 WSS 的 TLS 握手在 Nginx 节点完成。

| 客户端入口 | Nginx 转发目标 | 入口健康检查 |
| --- | --- | --- |
| HTTP `80` | 普通请求进 HTTP 池，`/ws` 和 `/ws/…` 进 WebSocket 池 | HTTP `GET /healthz` |
| HTTPS `443` | TLS 终止后路由到相同的 HTTP 和 WebSocket 池 | HTTPS `GET /healthz`，SNI 和 Host 使用站点域名。探针无法设置 SNI 时，可检查 `80` 上的 `/healthz` |
| TCP `9000` | 原始 TCP 字节流进 TCP 池，支持上层协议自行握手 | TCP 连接检查 |

[配置与负载均衡操作手册](docs/operations.md)涵盖配置文件入口、策略切换、校验和回滚。

## 部署到每台节点

1. 在 `nginx/http.d/20-site.conf` 中把 `app.example.com` 改成实际域名。根据应用实际路径调整 WebSocket 路由。默认 HTTP 和 HTTPS 都会转发，WebSocket 后端会收到原始路径。
2. 在 `nginx/http.d/10-upstreams.conf` 和 `nginx/stream.d/10-tcp.conf` 中替换示例地址。填写每台 Nginx 都能访问的后端 IP 和端口。HTTP 和 WebSocket 共用同一个应用端口时，两个池可以配置相同的地址。
3. 在每台主机放置该域名的完整证书链 `tls/fullchain.pem` 和对应私钥 `tls/privkey.pem`，限制私钥的文件访问权限。使用符号链接时，其目标也须在挂载目录中可访问。也可以在项目根目录的 `.env` 设置 `NGINX_TLS_DIR` 指向主机上的证书目录。
4. 在每台主机校验并启动。

   在包含 `docker-compose.yaml` 的项目目录中，按顺序逐条执行。每行是一条独立命令，行尾无需加反斜杠 `\`。前两项校验都通过后，再启动服务。

   ```bash
   docker compose config -q
   docker compose run --rm --no-deps --entrypoint nginx nginx -t
   docker compose up -d --wait
   docker compose ps
   ```

   | 命令 | 作用与结果 |
   | --- | --- |
   | `docker compose config -q` | 解析并校验 Compose 文件和变量替换后的配置。通过时通常没有输出。报错时检查 `docker-compose.yaml`、`.env` 和环境变量。 |
   | `docker compose run --rm --no-deps --entrypoint nginx nginx -t` | 创建临时容器，使用服务定义中的镜像、配置和证书挂载执行 `nginx -t`。`--entrypoint nginx` 替换镜像启动入口，第二个 `nginx` 是 Compose 服务名，`-t` 是传给 Nginx 的校验参数。`--no-deps` 跳过依赖服务，`--rm` 在退出后删除临时容器。通过时会看到 `syntax is ok` 和 `test is successful`。失败时按报错检查配置文件、挂载路径和证书。 |
   | `docker compose up -d --wait` | 在后台创建或更新服务，并等待健康检查通过。本项目检查容器内的 `/healthz` 和管理入口 `9081`。成功后可继续配置负载均衡入口，并按下文「验收」测试实际业务。 |
   | `docker compose ps` | 查看容器状态和宿主机端口映射。启动成功时，`nginx` 的 `STATUS` 应显示 `Up … (healthy)`，`PORTS` 应符合本节点的端口配置。 |

   启动失败时，运行 `docker compose ps -a` 查看已退出的容器，再运行 `docker compose logs --tail=100 nginx` 查看启动日志。若报端口已占用，检查宿主机端口占用及 `.env` 中的端口设置。

5. 在高可用四层负载均衡器上为 `80`、`443`、`9000` 建立 TCP 侦听，分别转发到各节点同端口。把站点 DNS 指向负载均衡入口。可在每台主机的 `.env` 用 `NGINX_BIND_IP` 指定私网 IPv4 地址，并通过网络防火墙或安全组限制节点入口只接受负载均衡器及其探针。

## Nginx UI 管理面板

每台节点的容器内同时运行 Nginx 和 Nginx UI。管理端口默认仅发布到宿主机的 `127.0.0.1:9180`。业务四层负载均衡器只配置业务端口。

### 初始化每台节点

1. 容器启动后，在部署主机读取一次性安装密钥。

   ```bash
   docker compose exec -T nginx cat /etc/nginx-ui/.install_secret
   ```

2. 在运维电脑建立 SSH 隧道，然后打开浏览器访问 `http://127.0.0.1:9180/`。登录部署主机时，可直接使用主机上的回环地址。

   ```bash
   ssh -N -L 9180:127.0.0.1:9180 ops@nginx-node-a
   ```

3. 在安装向导填写安装密钥、管理员账号和邮箱，并完成首次登录的 MFA 注册。首次设置窗口为启动后的 10 分钟。若已超时，在尚未初始化的节点重启容器后读取新密钥。初始化多台节点时可使用不同的本地转发端口，例如把第二台的 SSH 参数改为 `-L 9181:127.0.0.1:9180`。修改宿主机管理端口可在 `.env` 设置 `NGINX_UI_PORT`。

### 编辑及应用配置

- 在面板的「配置文件」中打开 `nginx.conf`、`http.d/10-upstreams.conf`、`http.d/20-site.conf` 或 `stream.d/10-tcp.conf`。这些文件与宿主机的 `nginx/` 目录一致。将已验收的改动记录到部署配置，便于其他节点使用同一版本。
- 用「站点」及「Streams」菜单新建配置时，分别通过 `sites-enabled/` 和 `streams-enabled/` 加载。已有端口 `80`、`443`、`9000` 和管理端口的监听都在现有配置中。增加新的 TCP/UDP 端口时，还需要在 Compose 和负载均衡器发布对应端口。
- 在目标节点校验配置并执行平滑重载。命令行备用操作见下文。业务证书仍由宿主机续期并通过只读目录加载。业务 JSON 日志使用 `docker compose logs nginx` 查看。
- 面板账号、数据库和节点设置保存在该节点的 `nginx_ui_data` 命名卷。升级镜像时保留此卷，备份时要纳入该卷以及宿主机的 `nginx/` 和证书目录。

### 从主面板管理其他节点

1. 首次安装完成后，选一台作为主面板。让主面板所在主机能经管理 VPN 访问各附属节点的管理端口。附属节点的 `.env` 示例为 `NGINX_UI_BIND_IP=10.50.0.12`。用防火墙只允许主节点和运维来源访问管理端口。应用端口绑定需要重新创建容器，请逐台摘流后操作。
2. 在附属节点的「设置 → 节点」复制 **Node Secret**。在主面板打开「节点 → 新增」，填入节点名、附属节点的管理地址（如 `http://10.50.0.12:9180`）和 Node Secret，然后启用节点。HTTP 管理地址应通过 VPN 或等效私有加密链路访问。

   也可以在主节点数据卷内的 `/etc/nginx-ui/app.ini` 声明节点，一台附属节点填一行。

   ```ini
   [cluster]
   Node = http://10.50.0.12:9180?name=nginx-node-b&node_secret=REPLACE_WITH_NODE_B_SECRET&enabled=true
   ```

   将 Node Secret 保存在主节点的私有 `app.ini` 中。用 `docker compose cp` 可以在主机的受限临时目录和容器之间复制该文件进行编辑。备份原文件，在摘流后的主节点重启容器以导入节点，再恢复业务流量。主面板节点列表的「从配置加载」也可以导入新增节点。

3. 在主面板顶部切换节点后，确认目标节点与修改路径再保存或重载。生产滚动发布时每次处理一台节点，恢复流量后再继续。

## 验收

`/healthz` 检查节点自身。通过负载均衡入口访问实际业务路径、连接 WebSocket 并完成一次应用消息交换，再用 TCP 客户端验证对应的业务协议。对其中一台节点执行摘流或故障演练，确认新连接仍可经其余节点访问。已经建立的 WebSocket 和 TCP 连接在所在节点故障时需要客户端重连。

HTTP 转发头使用 Nginx 看到的连接源地址。如果负载均衡保留客户端源地址，后端可以从 `X-Forwarded-For` 获取它。如果负载均衡改写源地址，需要在入口和 Nginx 两端配套配置 PROXY protocol，并限制入口只信任负载均衡器。原始 TCP 后端默认看到 Nginx 的连接源地址。

WebSocket 默认允许上游连续 1 小时无数据，TCP 默认空闲 5 分钟。长连接心跳间隔需低于链路上最短的空闲超时，包含外部负载均衡器的设置。

## 滚动更新和日志

逐台操作。先在负载均衡器摘流当前节点，按业务需要等待长连接处理完毕。更新配置或证书时，校验成功后再平滑重载。若从旧版纯 Nginx 容器升级，先备份配置，再用启动命令重新创建当前节点的容器，确认业务与面板健康后恢复流量。

```bash
docker compose exec -T nginx nginx -t &&
docker compose exec -T nginx nginx -s reload
docker compose logs --tail=50 nginx
```

确认该节点健康并恢复流量，再更新下一台。旧 worker 在重载后最多等待 30 秒，之后仍存活的连接会被关闭。访问日志为 JSON，WebSocket 和 TCP 的连接日志在会话结束时写入。
