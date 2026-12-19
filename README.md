# 音频快捷转换

音频快捷转换 1.5.3 是一款为 Apple 芯片 Mac 设计的本地音频转换工具。把录音、歌曲或整个文件夹拖入队列，试听后批量转换。只想转一首 MP3 时，也可以直接在访达里点右键。

**[下载 DMG](https://github.com/chenxiaoxing2001/AudioQuickConvert/releases/download/v1.5.3/AudioQuickConvert-1.5.3-macOS-arm64.dmg)**　·　**[下载 ZIP](https://github.com/chenxiaoxing2001/AudioQuickConvert/releases/download/v1.5.3/AudioQuickConvert-1.5.3-macOS-arm64.zip)**　·　[全部版本](https://github.com/chenxiaoxing2001/AudioQuickConvert/releases)　·　[使用说明](使用说明.md)　·　[反馈问题](https://github.com/chenxiaoxing2001/AudioQuickConvert/issues)

需要配备 **Apple 芯片**、运行 **macOS 15 或更高版本** 的 Mac。普通转换已内置转码工具，无需另装依赖或下载模型。音频在本机处理。

![浅色界面的批量转换队列，可查看每首音频的波形、BPM 和时长](docs/screenshots/main.png)

## 安装与使用

| 安装包 | 安装方法 |
| --- | --- |
| [ZIP 压缩包](https://github.com/chenxiaoxing2001/AudioQuickConvert/releases/download/v1.5.3/AudioQuickConvert-1.5.3-macOS-arm64.zip) | 解压后，将「音频快捷转换.app」拖入「应用程序」。包内附有《使用方法.txt》和《使用说明.md》。 |
| [DMG 磁盘映像](https://github.com/chenxiaoxing2001/AudioQuickConvert/releases/download/v1.5.3/AudioQuickConvert-1.5.3-macOS-arm64.dmg) | 双击打开 DMG，将「音频快捷转换.app」拖到窗口中的「应用程序」文件夹链接上。映像内附《使用方法.txt》。复制完成后弹出磁盘映像。 |

安装一种即可。

1. 打开应用，拖入音频或文件夹。在右侧选定输出格式和保存位置。不确定音质参数时，保持「自动」即可。
2. 点击右下角的转换按钮。完成后，点带绿色勾的格式名称，在访达中查看结果。

默认将结果保存在源文件旁，重名时自动编号。「转换后删除源文件」默认关闭。转换可能丢失封面和标签，建议保留原件。

> 1.5.3 使用本地签名，未经 Apple 公证。首次启动时，macOS 可能提示无法验证开发者。请确认下载来源，并按需核对[文件校验值](https://github.com/chenxiaoxing2001/AudioQuickConvert/releases/download/v1.5.3/SHA256SUMS.txt)。

## 转换与试听

| 用途 | 可选格式或操作 |
| --- | --- |
| 日常分享 | MP3、M4A、AAC、OGG、WMA |
| 无损保存 | FLAC、APE |
| 剪辑与混音 | WAV、AIFF，支持 32 位浮点 |
| 试听与定位 | 点击播放，点波形跳转，右键复制估计的 BPM |
| 访达快捷转换 | 在设置的「辅助功能」中启用访达扩展，再右键选择「转换为mp3」 |

转换有损音频为无损格式无法恢复已经丢失的细节。公开版处理常规音频，不提供受保护音频的解密导入功能。更多输入格式、采样率上限和声道规则见[完整说明](使用说明.md#自动识别与音质)。

## 可选的音频分离

在齿轮设置中打开「开启外挂分离模型」，选中直接包含模型文件的文件夹，再回到主页开启「分离音频」。

- **伴奏和人声**需要 Mel-Band RoFormer Inst V2，精简版文件为 `inst_v2.fp16.bin`。
- **主唱和和声**还需要 Mel-Band RoFormer Karaoke，精简版文件为 `karaoke.fp16.bin`。开启后保留四条分轨，可选 WAV 或 320 kbps MP3。

本次发布的[分离模型目录](分离模型/)仅提供文件夹结构。模型权重需另行准备，配置方法、作者署名、来源及校验值见[分离模型与作者](使用说明.md#分离模型与作者)。

### 模型来源

模型权重未随本仓库或发布包分发，请从原作者发布页获取，并在下载或使用前确认对应的许可与授权：

- **Mel-Band RoFormer Inst V2**：[unwa（pcunwa）的 Hugging Face 仓库](https://huggingface.co/pcunwa/Mel-Band-Roformer-Inst/tree/main)。本应用原版伴奏模型对应的[权重与配置提交](https://huggingface.co/pcunwa/Mel-Band-Roformer-Inst/commit/46b97befa70ae43e0ed0ee5b1a043f235fa864da)中包含 `melband_roformer_inst_v2.ckpt`、同名 JSON 与 ONNX 文件。
- **Mel-Band RoFormer Karaoke**：[UVR 模型发布页](https://github.com/TRvlvr/model_repo/releases/tag/all_public_uvr_models)收录了原始权重；[Hugging Face 上的镜像](https://huggingface.co/shiromiya/audio-separation-models/tree/main/mel_band_roformer_karaoke_aufr33_viperx)由 shiromiya 维护。
- **精简版 `.bin`**：由本项目使用 `Source/CompactModels.py` 从上述原始权重转换得到，同样不随仓库分发；转换方式与校验值见[分离模型与作者](使用说明.md#分离模型与作者)。

![深色界面下的 WAV 输出与分离选项](docs/screenshots/separation.png)

## 从源码构建

在 Apple 芯片 Mac 上安装 Xcode Command Line Tools。开发时使用 Swift 6.2.3 和 macOS 26.2 SDK，应用最低部署目标为 macOS 15。

1. 下载 [v1.5.3 源码](https://github.com/chenxiaoxing2001/AudioQuickConvert/archive/refs/tags/v1.5.3.zip)并解压。
2. 下载同版本的[构建依赖](https://github.com/chenxiaoxing2001/AudioQuickConvert/releases/download/v1.5.3/AudioQuickConvert-1.5.3-build-deps-arm64.tar.gz)，将压缩包放在源码根目录。它包含 FFmpeg、Monkey’s Audio、ONNX Runtime 和 LibTorch 的构建所需文件。
3. 在源码根目录执行以下命令。构建脚本会校验应用签名和动态库，并测试九种输出格式。

```sh
tar -xzf AudioQuickConvert-1.5.3-build-deps-arm64.tar.gz
bash Source/build.sh
bash Source/test-release.sh
```

构建产物位于源码根目录。构建和测试均不会安装应用。如需安装，运行 `bash Source/install.sh`，它会替换当前用户「应用程序」目录里的同标识旧版。可选分离测试见[回归测试说明](使用说明.md#运行-153-回归测试)。

## 开源许可

本仓库中由尘小星w（chenxiaoxing2001）编写的应用源码、构建脚本和测试代码采用 [MIT 许可证](LICENSE)，包括公开版 v1.5.3 中的这些代码。你可以使用、修改、商用和再分发这些代码，也可以发布闭源修改版。分发代码副本或其实质性部分时，请保留版权声明和许可声明。

第三方代码、依赖库和外部模型权重（含转换版本）各自遵循原有条款。上述授权仅适用于项目自有代码。

The [MIT License](LICENSE) covers the project's own source code, build scripts and tests, including those in the public v1.5.3 release. Third-party components and external model weights remain subject to their respective terms.

## 第三方组件

第三方组件保留各自的版权和许可，详见[来源及许可清单](Engines/Notices.txt)。[FFmpeg 及音频库对应源码](https://github.com/chenxiaoxing2001/AudioQuickConvert/releases/download/v1.5.3/FFmpeg-9.0-arm64-source.tar.gz)包含离线构建脚本。外部分离模型的作者、来源和授权说明见[分离模型与作者](使用说明.md#分离模型与作者)。
