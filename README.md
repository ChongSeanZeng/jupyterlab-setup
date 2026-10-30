# JupyterLab 复现包

在一台新的 Ubuntu 虚拟机上,复现 `https://<域名>/lab/` 这套 JupyterLab 服务:

- 固定 token 登录,可以另外设置密码
- 能访问整个文件系统(权限等同运行服务的用户),终端已开启
- 预装 DuckDB、Polars、Altair、hvPlot/Bokeh/Panel,以及它们在 JupyterLab 里需要的前端扩展
- 两个样例 notebook:`wcvp_demo.ipynb`(基础用法)、`wcvp_interactive.ipynb`(交互式图表)
- 自动下载 Kew WCVP 植物数据,导入 DuckDB
- systemd 服务,开机自启

已在全新的 Ubuntu 24.04 上测试过。

## 目录

```
setup.sh                      安装脚本(可以重复运行)
requirements.txt              Python 包,版本与源机器一致
config/
  jupyter_server_config.py    Jupyter 配置模板(setup.sh 会填入 token、端口等)
  jupyterlab.service          systemd 服务模板
  nginx-lab.conf              nginx 反代片段,需要手动加到站点配置
  user-settings/              JupyterLab 界面设置(关闭了新闻推送)
notebooks/                    样例 notebook(不含输出)
```

## 安装

把整个目录拷到新机器上,用**将来运行服务的那个用户**(需要有 sudo 权限,不要用 root)执行:

```bash
cd jupyterlab-setup
./setup.sh
```

脚本会依次执行:
1. 用 apt 安装 `python3-venv`、`curl`、`unzip`
2. 创建 `~/.venv`,安装 `requirements.txt`
3. 生成 `~/.jupyter/jupyter_server_config.py`(权限 600)
4. 复制 notebook 到 `~/notebooks/`
5. 下载 WCVP(约 88MB),解压到 `~/analytics-stack/wcvp/`,导入 `wcvp.duckdb`,并核对行数
6. 安装并启动 `jupyterlab.service`

最后会打印出 **token**,请保存好。

### 可选参数(环境变量)

| 变量 | 默认值 | 说明 |
|---|---|---|
| `JUPYTER_TOKEN` | 自动生成;重复运行时保留原有的 | 指定固定 token |
| `JUPYTER_PASSWORD` | 不设置 | 另外设置一个登录密码(保存为 argon2 哈希,token 仍然有效) |
| `PORT` | `8888` | 本机监听端口 |
| `IP` | `127.0.0.1` | 监听地址。走反代时保持 127.0.0.1 |
| `BASE_URL` | `/lab/` | URL 前缀,必须以 `/` 开头和结尾 |
| `VENV` | `~/.venv` | Python 虚拟环境路径 |
| `SKIP_DATA=1` | | 不下载 WCVP 数据 |
| `REFRESH_DATA=1` | | 已有数据时也重新下载导入(用于 Kew 发布新版后更新) |
| `FORCE_NOTEBOOKS=1` | | 覆盖 `~/notebooks/` 里已有的同名 notebook(默认不覆盖) |
| `SKIP_SYSTEMD=1` | | 不安装 systemd 服务(例如在容器里) |

示例:

```bash
JUPYTER_TOKEN='换成你的token' JUPYTER_PASSWORD='换成你的密码' ./setup.sh
```

## 配置反向代理

脚本不会修改 nginx。把 `config/nginx-lab.conf` 的内容加到站点的 `server { ... }` 块里:

- **aaPanel / 宝塔**:网站 → 站点 → 设置 → 配置文件,粘贴到 `#SERVER-BLOCK START` 和 `#SERVER-BLOCK END` 之间。只有这个区块里的内容,在面板重新生成配置时会保留;写在别处的可能被覆盖。
- **普通 nginx**:粘贴到对应的 `server` 块,然后执行 `sudo nginx -t && sudo systemctl reload nginx`。

需要注意:
- 片段里有 `auth_basic off`。如果站点开了 Basic Auth,`/lab/` 不再要求它,只用 Jupyter 的 token。否则要登录两次,而且 Jupyter 返回的 401/403 会让浏览器反复弹出密码框。
- 内核和终端依赖 WebSocket。片段里的 `Upgrade`/`Connection` 头不能删。
- 如果改了 `PORT`,片段里的 `8888` 也要一起改。

然后打开 `https://<域名>/lab/`,输入 token。

## 安全提醒

这个服务能访问整个文件系统,并且开了终端。**拿到 token 就等于拿到运行服务的用户的 shell**,如果这个用户有 sudo,就等于拿到整台机器。所以:
- token 不要发到群里或公开的地方
- 只通过 HTTPS 访问
- 更换 token:修改 `~/.jupyter/jupyter_server_config.py` 中的 `c.IdentityProvider.token`,然后执行 `sudo systemctl restart jupyterlab`;或者用 `JUPYTER_TOKEN=新token ./setup.sh` 重新运行脚本

## 日常管理

```bash
systemctl status jupyterlab         # 运行状态
journalctl -u jupyterlab -f         # 实时日志
sudo systemctl restart jupyterlab   # 重启(会关闭所有正在运行的内核)
```

新装的 JupyterLab 前端扩展不需要重启服务,刷新浏览器页面就会加载。

## 样例 notebook 说明

- 数据路径:`~/analytics-stack/wcvp/`(`wcvp.duckdb` 和原始 CSV)
- 中间产物:`~/notebooks/data/`(由 `wcvp_demo.ipynb` 生成的 Parquet;`wcvp_interactive.ipynb` 发现没有时会自动生成)
- **Altair 图**的 JavaScript 从 `cdn.jsdelivr.net` 加载,浏览器需要能访问这个 CDN。JupyterLab 自带的 Vega 渲染器最高只支持 Vega-Lite v5,而 Altair 6 输出 v6,所以用的是 HTML 输出。
- 打开别人保存的 notebook 时,图可能不显示(notebook 未被标记为可信)。重新运行单元格即可,或者执行 `jupyter trust xxx.ipynb`。
- `wcvp_interactive.ipynb` 最后一节的 Panel 控件需要内核在运行才能交互,其余图表保存后不运行也能交互。

## 与源机器的差异

- 源机器的 `~/.venv` 还装了其他项目的包;这里只装 JupyterLab 和 notebook 需要的包。
- 源机器的 token 和密码哈希**没有**放进本目录,新机器会使用新的 token。
- 源机器上的 DuckDB UI 服务(`duckdb-ui.service`,站点根路径)不在本包范围内。
