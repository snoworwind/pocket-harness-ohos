---
name: pocket-harness-documents
description: Use alongside the office skill for Pocket Harness LibreOffice document tasks with document_convert, document_recalculate, and document_render, including known limitations and chart workarounds.
---

# LibreOffice 文档工具

- 先用 `skill` 加载 `office`。`document_convert` 转格式，`document_recalculate` 重算表格公式，`document_render` 输出页面、幻灯片或工作表图像，也可直接渲染 PDF。
- 输入放在工作区。按工具返回的路径和说明保存结果，再从工作区交付。
- ARM64 安装包内置这些工具。正式任务通过上述工具调用，它们会为原生 worker 配置系统字体。若失败，记录工具返回的错误和失败步骤。
- 已知限制：原生图表不可用——`docx`/`ods` 含图表会直接失败，`xlsx`/`pptx` 转换或渲染时图表空白，`xlsx`/`ods` 带图表 `document_recalculate` 失败；需要图表请用 `Pillow` 生成静态图插入（`xlsx` 仅重算公式可先剥离图表再加回）。
