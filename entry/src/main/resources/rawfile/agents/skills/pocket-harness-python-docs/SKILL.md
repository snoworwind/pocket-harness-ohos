---
name: pocket-harness-python-docs
description: Use the bundled Python libraries for documents, images, NumPy, pandas, headless Matplotlib, aiohttp, WebSockets, file watching, text search, tiktoken, serialization, compression, cryptography and process information.
---

# Python 内置库

- Python 3.12 运行时已内置以下包与原生扩展，可直接在脚本或终端命令中 `import` 使用，无需再执行 `pip install`：
  - **Word**：`python-docx`（`import docx`）
  - **Excel**：`openpyxl`（读写 `.xlsx`）、`XlsxWriter`（生成 `.xlsx`）与 `et_xmlfile`
  - **PowerPoint**：`python-pptx`（`import pptx`）
  - **PDF**：`pypdf`（拆分、合并、文本/元数据提取）
  - **XML / 图像**：静态编译的 `lxml`（`etree`、`_elementpath`、`builder`、`objectify`、`sax`，底层链入 `libxml2`/`libxslt`）与 `Pillow`（`from PIL import Image, ImageDraw, ImageFont`，支持 JPEG/PNG/WebP 与 FreeType 字体）
  - **文本搜索**：用 `regex` 匹配 Unicode 属性，用 `pyahocorasick`（`import ahocorasick`）一次查找多个关键词。
  - **序列化**：`msgspec.json` 和 `msgspec.msgpack` 支持编解码和类型校验。
  - **压缩与校验**：`brotli`、`lz4.frame`（含帧头）和 `lz4.block`（原始块），以及非加密哈希 `xxhash`。
  - **数值与绘图**：`numpy`、`matplotlib`（默认 Agg，使用 `plt.savefig("chart.png")` 输出图片）。
  - **表格与统计**：`import pandas as pd`，可用 `pd.read_csv`、`pd.read_excel`、`DataFrame.groupby`、`DataFrame.to_excel`。读写 xlsx 可指定 `engine="openpyxl"`。
  - **异步网络**：`aiohttp`、`httptools`、`websockets`、`multidict`、`yarl`、`frozenlist`、`propcache`。
  - **认证与工具**：`bcrypt`、PyNaCl（`import nacl.signing`）、`markupsafe`、`wrapt`、`watchfiles`（可用 `force_polling=True` 监听指定目录）。
  - **分词与模糊搜索**：`tiktoken`（首次使用预设编码需联网下载词表）、`rapidfuzz`。
  - **数据解析**：`pydantic_core`、`jiter`、`msgspec.json`、`ormsgpack`、`msgpack`、`yaml`（`yaml.CSafeLoader`）、`zstandard`。
  - **其他扩展**：`cffi`、`cryptography`、`greenlet`、`psutil`。进程信息受应用沙箱限制，鸿蒙上 `psutil.users()` 不可用。
- 新建虚拟环境时可用 `python3 -m venv --system-site-packages .venv` 访问随包的库。
- 需要将生成的 `.docx` / `.xlsx` / `.pptx` / `.pdf` 转为 PDF 或页面图片预览时，可配合 `document_convert` / `document_render` / `document_recalculate` 使用。注意 `~/`（`$HOME`）与当前工作区不是同一目录，`document_*` 工具只读取工作区内文件，脚本生成的产物请直接写到工作区（当前工作目录）下。
