# OpenHarmony Go

构建输入为 Go 官方 `go1.27.5.src.tar.gz` 和同目录的 `openharmony.patch`。
源码版本、SHA-256 与补丁 SHA-256 共同标识工具链缓存。脚本在干净的临时目录中以
`patch --fuzz=0` 应用补丁，构建完成后移入目标目录。旧缓存不自动删除。

补丁基于 Ember5843/go-ohos-1.26 的 `2250c52c05f27a0713c6c8741d733a0e00ee728d`
相对官方 go1.26.5 的移植改动，最初来自 OpenHarmony SIG 的 ohos_golang_go。
保留平台注册、ARM64 TLSDESC、musl 启动和标准库适配，排除上游测试数据删除、
宿主机生成的编译配置和无关文件。许可见 [LICENSE](LICENSE)。构建不访问上述分支。

升级时对照官方源码更新补丁，特别检查 ARM64 指令、重定位编号以及 runtime 初始化顺序。
同步更新 `fetch_go_ohos.sh` 和来源清单，检查引导 Go 的最低版本。运行
`node --test tests/go-ohos-pin.cjs` 和 `python3 tests/hap-actions.py`，
再通过 Build HAP 重建 gh、git-lfs、shfmt 和 yq。真机需单独验证四个命令的加载和执行。
