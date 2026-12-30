# Nginx 配置与负载均衡操作手册

## 到哪里修改

| 要改的内容 | 宿主机文件 | 操作 |
| --- | --- | --- |
| Worker 数量、连接上限、全局 TLS 和日志 | `nginx/nginx.conf` | 修改对应的全局指令、`events` 或 `http` 块 |
| 后端 IP、端口、权重、主备 | `.env` | 修改 `NGINX_HTTP_BACKEND_*`、`NGINX_WS_BACKEND_*`、`NGINX_TCP_BACKEND_*` 及对应的 `_PARAMS` |
| HTTP/HTTPS 与 WebSocket/WSS 均衡策略 | `nginx/http.d/10-upstreams.conf` | 修改 `upstream http_backend` 或 `upstream websocket_backend` |
| 域名、证书路径、WebSocket 路由与 HTTP 超时 | `nginx/http.d/20-site.conf` | 修改业务 `server` 或相应 `location` |
| TCP 均衡策略和超时 | `nginx/stream.d/10-tcp.conf` | 在 `upstream tcp_backend` 改策略，在 `server` 改超时 |
| 宿主机绑定与端口、容器监听和探针、面板地址 | `.env` | 核对[端口分配表](../README.md#端口分配)后修改对应的 `.env` 变量，见[端口修改示例](../README.md#修改-nginx_01-宿主机端口) |
| 客户端流量如何分配到多台 Nginx | 外部四层负载均衡器 | 修改监听器、目标节点和健康检查 |

`nginx.conf` 已通过 `include` 加载 HTTP 和 TCP 子配置。修改连接容量时，例如在现有 `events` 块将 `worker_connections 4096;` 改为 `worker_connections 8192;`。这个值按 worker 计算，客户端和上游连接都计入上限，也都占用文件描述符。调整前后检查 Compose 的 `ulimits.nofile` 与节点的实际连接量。修改后按下方流程校验和重载。

## 选择后端策略

策略写在对应的 `upstream` 块中，每个池只启用一种策略。项目当前三个池均使用 `least_conn;`。切换时先注释掉当前生效的策略，再启用目标候选行。轮询使用 Nginx 默认行为，将该池的策略指令保持为注释即可。

| 策略 | 在 `upstream` 中的写法 | 适用协议 | 何时选用 |
| --- | --- | --- | --- |
| 轮询 | 无策略指令，后端使用默认权重 | 全部 | 后端容量相近，请求耗时比较均匀 |
| 加权轮询 | 无策略指令，在对应的 `_PARAMS` 中设 `weight=3`、`weight=1` | 全部 | 后端容量不同，希望新请求或连接长期大致按权重分配 |
| 最少连接 | `least_conn;` | 全部 | 请求耗时差异较大，或 WebSocket、TCP 长连接较多 |
| 随机二选一 | `random two least_conn;` | 全部 | 多个代理各自向同一组后端分发流量，用随机抽样分散选择 |
| 客户端 IP 哈希 | `ip_hash;` | HTTP/HTTPS/WS/WSS | 需要浏览器后续请求倾向同一后端。IPv4 只取前三个字节，IPv6 使用完整地址 |
| 来源地址一致性哈希 | `hash $remote_addr consistent;` | 全部 | 用完整来源 IP 分配后端，并减少增减后端造成的映射变化 |
| 路径一致性哈希 | `hash $uri consistent;` | HTTP/HTTPS | 按规范化后的路径分配请求，适用于按路径分片的缓存。查询参数不参与分配 |

`weight` 是后端参数。它也能影响最少连接等策略的选择。示例中的 3:1 是加权轮询的期望比例，可以用足够多的新请求或连接，结合日志观察分布。

对使用 IP 的策略，先在 JSON 日志确认 `client` 字段。有 NAT 或入口负载均衡改写源地址时，多位用户可能被归到同一个地址，导致分布不均。固定的 WebSocket 路径（例如 `/ws`）也会让路径哈希集中到同一后端。需要跨多个 Nginx 尽量保持哈希结果一致时，各节点应使用相同的哈希指令、后端地址、顺序和权重。后端故障、扩缩容或客户端地址变化时仍可能重新分配，会话状态应由应用共享。

### 示例 1 · HTTP 按 3:1 分流

在 `nginx/http.d/10-upstreams.conf` 的 `http_backend` 块注释掉 `least_conn;`，以使用默认轮询。将以下值写入 `.env`，保留两个 `NGINX_HTTP_BACKEND_*` 地址。

```dotenv
NGINX_HTTP_BACKEND_01_PARAMS='weight=3 max_fails=2 fail_timeout=10s'
NGINX_HTTP_BACKEND_02_PARAMS='weight=1 max_fails=2 fail_timeout=10s'
```

按下方步骤应用后，向同一 Nginx 节点重复发送相同的轻量业务请求，在访问日志比较成功请求命中的 `upstream`。

### 示例 2 · WebSocket 使用主备

在 `websocket_backend` 中保留 `least_conn;`，并将第二个后端设为备用。

```dotenv
NGINX_WS_BACKEND_02_PARAMS='backup'
```

主后端可用时，新连接使用主后端。主后端不可用后，新握手可在现有重试规则允许时发往备用后端。恢复主后端后用新连接验证回切。

`backup` 是后端角色，可与轮询或最少连接搭配。使用 `ip_hash`、`hash` 或 `random` 前先移除该池的 `backup` 参数。已经建立的 WebSocket 或 TCP 连接遇到后端故障后需要由客户端重连。

### 示例 3 · TCP 按来源地址分配

在 `nginx/stream.d/10-tcp.conf` 的 `tcp_backend` 块注释掉 `least_conn;`，再启用 `hash $remote_addr consistent;`。保留 `include /etc/nginx-env/tcp-backends.conf;` 以加载 `.env` 中的后端。平滑重载后，用相同来源多次建立新连接，检查连接日志中的上游，再换用不同来源验证分布。

### 添加、摘除或临时停用后端

增容时在 `.env` 添加对应池的变量，例如 `NGINX_HTTP_BACKEND_03`，在 `docker-compose.yaml` 的 `configs.http_backends.content` 中按现有条目添加一行引用该变量的 `server` 指令。其他池分别使用 `websocket_backends` 和 `tcp_backends`。临时停用时在对应的 `_PARAMS` 中加入 `down`，维护结束后移除。每次变更均按下节应用。

## 应用地址和端口变更

Compose 在创建容器时根据 `.env` 挂载配置片段。修改后端地址、`_PARAMS` 或容器监听时，先校验新配置，再重新创建使用这些片段的服务。[运维脚本](../README.md#运维脚本)的 `recreate <服务>` 会先校验，再强制重建指定服务并检查健康状态。下面的命令适用于两个业务节点和面板均部署在同一台主机的情况。

```bash
docker compose config -q
docker compose run --rm --no-deps -T --entrypoint nginx nginx_01 -t
docker compose run --rm --no-deps -T --entrypoint nginx nginx_02 -t
```

在外部负载均衡器上摘除一个业务节点并等待连接排空后，运行该节点的更新命令。验收并恢复流量后，再更新另一节点。两节点更新结束后重建面板，使其校验时使用相同的片段。每条命令均单独执行，已部署的服务才需要更新。用脚本时，Windows 执行 `.\scripts\nginx.bat recreate nginx_01`，Linux 执行 `sh scripts/nginx.sh recreate nginx_01`，再按同样顺序操作其余服务。

```bash
docker compose up -d --wait --force-recreate nginx_01
docker compose up -d --wait --force-recreate nginx_02
docker compose up -d --wait --force-recreate nginx_ui
docker compose ps
```

仅修改面板的应用监听、代理监听或健康检查时，只需更新 `nginx_ui`。仅修改宿主机绑定或发布端口时，按 [端口修改示例](../README.md#修改-nginx_01-宿主机端口)更新对应服务。回滚时恢复原 `.env`，再用相同的步骤重建受影响的服务。

## 备份、重载与回滚 Nginx 文件

1. 从外部负载均衡器摘除准备修改的 Nginx 节点，按业务要求等待已有连接排空。在该节点宿主机的项目根目录备份即将修改的文件。以下以修改 HTTP/WS 负载均衡策略和第一个业务服务为例。同机的两个业务服务共用磁盘配置，按节点分别重载。

   ```bash
   backup_dir=$(mktemp -d)
   cp -p nginx/http.d/10-upstreams.conf "$backup_dir/"
   ```

2. 在宿主机编辑该文件，也可以在该主机的 Nginx UI「配置文件」中保存。修改 TCP 或全局配置时，分别编辑 `stream.d/10-tcp.conf` 或 `nginx.conf`。面板保存后，用脚本的 `reload nginx_01` 或下列命令校验并重载业务服务。将 `nginx_01` 改为 `nginx_02` 可操作第二节点。

   ```bash
   docker compose exec -T nginx_01 nginx -t &&
   docker compose exec -T nginx_01 nginx -s reload
   ```

3. 在节点上验证健康端点，再通过真实的 HTTP/HTTPS 业务接口、WebSocket 客户端或 TCP 客户端测试刚改的路径和策略。`/healthz` 验证入口是否可用，业务请求和连接日志用于验证上游分配。以下示例通过 `nginx_01` 的宿主机端口 `3865` 直接探测 HTTPS。执行前替换示例域名、节点地址和实际宿主机端口。

   ```bash
   curl -fsS --resolve app.example.com:3865:192.0.2.101 https://app.example.com:3865/healthz
   docker compose logs --since=10m nginx_01
   ```

   用日志的 `upstream` 判断选中的后端。如果有重试，日志可能记录多个上游地址，HTTP 的 `upstream_status` 按顺序记录结果。WebSocket 和 TCP 日志在会话结束后写入。节点验收通过后恢复流量，再摘流并重载另一业务节点。

4. 如需回滚，先恢复该宿主机的原始文件，再依次校验和重载已应用变更的业务节点。若配置语法校验失败，先修复或回滚文件，然后再发重载信号。

   ```bash
   cp -p "$backup_dir/10-upstreams.conf" nginx/http.d/10-upstreams.conf
   docker compose exec -T nginx_01 nginx -t &&
   docker compose exec -T nginx_01 nginx -s reload
   ```
