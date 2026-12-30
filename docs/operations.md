# Nginx 配置与负载均衡操作手册

## 到哪里修改

| 要改的内容 | 宿主机文件 | 操作 |
| --- | --- | --- |
| Worker 数量、连接上限、全局 TLS 和日志 | `nginx/nginx.conf` | 修改对应的全局指令、`events` 或 `http` 块 |
| HTTP/HTTPS 后端与策略 | `nginx/http.d/10-upstreams.conf` | 修改 `upstream http_backend` |
| WebSocket/WSS 后端与策略 | `nginx/http.d/10-upstreams.conf` | 修改 `upstream websocket_backend` |
| 域名、证书路径、WebSocket 路由与 HTTP 超时 | `nginx/http.d/20-site.conf` | 修改业务 `server` 或相应 `location` |
| TCP 后端、策略和超时 | `nginx/stream.d/10-tcp.conf` | 在 `upstream tcp_backend` 改后端和策略，在 `server` 改侦听端口和超时 |
| 宿主机端口发布 | `docker-compose.yaml` 或 `.env` | 按节点设置 `NGINX_01_*_PORT` 或 `NGINX_02_*_PORT`，然后重新创建该业务容器。见 [端口修改示例](../README.md#修改-nginx_01-宿主机端口)。 |
| 客户端流量如何分配到多台 Nginx | 外部四层负载均衡器 | 修改监听器、目标节点和健康检查 |

`nginx.conf` 已通过 `include` 加载 HTTP 和 TCP 子配置。修改连接容量时，例如在现有 `events` 块将 `worker_connections 4096;` 改为 `worker_connections 8192;`。这个值按 worker 计算，客户端和上游连接都计入上限，也都占用文件描述符。调整前后检查 Compose 的 `ulimits.nofile` 与节点的实际连接量。修改后按下方流程校验和重载。

## 选择后端策略

策略写在对应的 `upstream` 块中，每个池只启用一种策略。项目当前三个池均使用 `least_conn;`。切换时先注释掉当前生效的策略，再启用目标候选行。轮询使用 Nginx 默认行为，将该池的策略指令保持为注释即可。

| 策略 | 在 `upstream` 中的写法 | 适用协议 | 何时选用 |
| --- | --- | --- | --- |
| 轮询 | 无策略指令，后端使用默认权重 | 全部 | 后端容量相近，请求耗时比较均匀 |
| 加权轮询 | 无策略指令，在 `server` 上设 `weight=3`、`weight=1` | 全部 | 后端容量不同，希望新请求或连接长期大致按权重分配 |
| 最少连接 | `least_conn;` | 全部 | 请求耗时差异较大，或 WebSocket、TCP 长连接较多 |
| 随机二选一 | `random two least_conn;` | 全部 | 多个代理各自向同一组后端分发流量，用随机抽样分散选择 |
| 客户端 IP 哈希 | `ip_hash;` | HTTP/HTTPS/WS/WSS | 需要浏览器后续请求倾向同一后端。IPv4 只取前三个字节，IPv6 使用完整地址 |
| 来源地址一致性哈希 | `hash $remote_addr consistent;` | 全部 | 用完整来源 IP 分配后端，并减少增减后端造成的映射变化 |
| 路径一致性哈希 | `hash $uri consistent;` | HTTP/HTTPS | 按规范化后的路径分配请求，适用于按路径分片的缓存。查询参数不参与分配 |

`weight` 是后端参数。它也能影响最少连接等策略的选择。示例中的 3:1 是加权轮询的期望比例，可以用足够多的新请求或连接，结合日志观察分布。

对使用 IP 的策略，先在 JSON 日志确认 `client` 字段。有 NAT 或入口负载均衡改写源地址时，多位用户可能被归到同一个地址，导致分布不均。固定的 WebSocket 路径（例如 `/ws`）也会让路径哈希集中到同一后端。需要跨多个 Nginx 尽量保持哈希结果一致时，各节点应使用相同的哈希指令、后端地址、顺序和权重。后端故障、扩缩容或客户端地址变化时仍可能重新分配，会话状态应由应用共享。

### 示例 1 · HTTP 按 3:1 分流

在 `nginx/http.d/10-upstreams.conf` 中替换 `http_backend` 块，并用实际地址替换示例 IP。保留同文件中的 `websocket_backend`。向同一 Nginx 节点重复发送相同的轻量业务请求，在访问日志比较成功请求命中的 `upstream`。

```nginx
upstream http_backend {
    zone http_backend 64k;

    # 使用默认轮询，两个健康后端的期望分配比例约为 3:1。
    server 192.0.2.11:8080 weight=3 max_fails=2 fail_timeout=10s;
    server 192.0.2.12:8080 weight=1 max_fails=2 fail_timeout=10s;

    keepalive 32;
}
```

### 示例 2 · WebSocket 使用主备

替换 `websocket_backend` 块。只要主后端可用，新连接使用主后端。主后端不可用后，新握手可在现有重试规则允许时发往备用后端。恢复主后端后用新连接验证回切。

```nginx
upstream websocket_backend {
    zone websocket_backend 64k;
    least_conn;

    server 192.0.2.11:8081 max_fails=2 fail_timeout=10s;
    server 192.0.2.12:8081 backup;

    keepalive 32;
}
```

`backup` 是后端角色，可与轮询或最少连接搭配。使用 `ip_hash`、`hash` 或 `random` 前先移除该池的 `backup` 参数。已经建立的 WebSocket 或 TCP 连接遇到后端故障后需要由客户端重连。

### 示例 3 · TCP 按来源地址分配

替换 `nginx/stream.d/10-tcp.conf` 中的 `tcp_backend` 块，保留下面的侦听配置。同一来源多次建立新连接，验证连接日志中记录的上游。用不同来源地址检查分布。

```nginx
upstream tcp_backend {
    zone tcp_backend 64k;
    hash $remote_addr consistent;

    server 192.0.2.21:9100 max_fails=2 fail_timeout=10s;
    server 192.0.2.22:9100 max_fails=2 fail_timeout=10s;
}
```

### 添加、摘除或临时停用后端

增容时在目标池内新增 `server 实际地址:端口;`，需要权重、失败阈值或备用角色时加对应参数。临时停用可在对应的 `server` 行添加 `down`，再校验和重载。维护完成后移除 `down` 并再次校验和重载。修改后端名单会改变新请求或连接的分配。

## 备份、应用与回滚

1. 从外部负载均衡器摘除准备修改的 Nginx 节点，按业务要求等待已有连接排空。在该节点宿主机的项目根目录备份即将修改的文件。以下以 HTTP/WS 后端文件和第一个业务服务为例。同机的两个业务服务共用磁盘配置，按节点分别重载。

   ```bash
   backup_dir=$(mktemp -d)
   cp -p nginx/http.d/10-upstreams.conf "$backup_dir/"
   ```

2. 在宿主机编辑该文件，也可以在该主机的 Nginx UI「配置文件」中保存。修改 TCP 或全局配置时，分别编辑 `stream.d/10-tcp.conf` 或 `nginx.conf`。面板保存后，按以下命令校验并重载业务服务。将 `nginx_01` 改为 `nginx_02` 可操作第二节点。

   ```bash
   docker compose exec -T nginx_01 nginx -t &&
   docker compose exec -T nginx_01 nginx -s reload
   ```

3. 在节点上验证健康端点，再通过真实的 HTTP/HTTPS 业务接口、WebSocket 客户端或 TCP 客户端测试刚改的路径和策略。`/healthz` 验证入口是否可用，业务请求和连接日志用于验证上游分配。以下示例通过 `nginx_01` 的宿主机端口 `8442` 直接探测 HTTPS。执行前替换示例域名、节点地址和实际宿主机端口。

   ```bash
   curl -fsS --resolve app.example.com:8442:192.0.2.101 https://app.example.com:8442/healthz
   docker compose logs --since=10m nginx_01
   ```

   用日志的 `upstream` 判断选中的后端。如果有重试，日志可能记录多个上游地址，HTTP 的 `upstream_status` 按顺序记录结果。WebSocket 和 TCP 日志在会话结束后写入。节点验收通过后恢复流量，再摘流并重载另一业务节点。

4. 如需回滚，先恢复该宿主机的原始文件，再依次校验和重载已应用变更的业务节点。若配置语法校验失败，先修复或回滚文件，然后再发重载信号。

   ```bash
   cp -p "$backup_dir/10-upstreams.conf" nginx/http.d/10-upstreams.conf
   docker compose exec -T nginx_01 nginx -t &&
   docker compose exec -T nginx_01 nginx -s reload
   ```
