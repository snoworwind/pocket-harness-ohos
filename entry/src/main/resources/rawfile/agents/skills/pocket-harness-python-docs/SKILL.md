---
name: pocket-harness-python-docs
description: Use when creating or processing Word, Excel, PowerPoint, PDF, XML, or image files with Pocket Harness built-in Python libraries such as python-docx, openpyxl, XlsxWriter, python-pptx, pypdf, lxml, and Pillow.
---

# Python 文档与图像处理库

- Python 3.12 运行时已内置以下包与原生扩展，可直接在脚本或终端命令中 `import` 使用，无需再执行 `pip install`：
  - **Word**：`python-docx`（`import docx`）
  - **Excel**：`openpyxl`（读写 `.xlsx`）、`XlsxWriter`（生成 `.xlsx`）与 `et_xmlfile`
  - **PowerPoint**：`python-pptx`（`import pptx`）
  - **PDF**：`pypdf`（拆分、合并、文本/元数据提取）
  - **XML / 图像**：静态编译的 `lxml`（`etree`、`_elementpath`、`builder`、`objectify`、`sax`，底层链入 `libxml2`/`libxslt`）与 `Pillow`（`from PIL import Image, ImageDraw, ImageFont`，支持 JPEG/PNG/WebP 与 FreeType 字体）
- 需要将生成的 `.docx` / `.xlsx` / `.pptx` / `.pdf` 转为 PDF 或页面图片预览时，可配合 `document_convert` / `document_render` / `document_recalculate` 使用。注意 `~/`（`$HOME`）与当前工作区不是同一目录，`document_*` 工具只读取工作区内文件，脚本生成的产物请直接写到工作区（当前工作目录）下。
