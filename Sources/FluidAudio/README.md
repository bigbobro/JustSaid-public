# FluidAudio · Nemotron 3

来源为 [Fluid Inference / FluidAudio](https://github.com/FluidInference/FluidAudio/tree/3621c8fb889383080793f417c42badb045334d23/Sources/FluidAudio)，固定提交 `3621c8fb889383080793f417c42badb045334d23`。
Apache-2.0 全文见 `Support/ThirdPartyNotices.txt`。状态更新器保留了从 NVIDIA NeMo
Sortformer 的 `SortformerModules.streaming_update_async` 移植的说明，上游未注明 NeMo 的具体提交。

## 原文件 SHA-256

路径相对上游 `Sources/FluidAudio/`，按下列清单取文件，再按文件名平铺。

```text
63ef2edccd414c540504d377f86c895724a1766cd2230487c8fa6fc3a0ecee96  Diarizer/Nemotron3/Nemotron3Diarizer.swift
5b81dab3a7800feadac705b8cc2069dcec8478c1e5c6338b94e213266830a7d3  Diarizer/Nemotron3/Nemotron3Models.swift
c311d2924d0fa19d88b3493bb73883834e582af88536d8c29144c465586e6af8  Diarizer/Nemotron3/Nemotron3StateUpdater.swift
56e66f5624a883f878144a63795f162f0c37ad2310e58ce5a365d04e74b3d693  Diarizer/Nemotron3/Nemotron3Types.swift
bc6df7fb1d2256a7045174cd955de4c4dcc98369cec25f718a0803c1b6aec627  Shared/ANEMemoryOptimizer.swift
074aa8b0780a8f6b6ece0ea06c54a1d715f130389f44c9203f5b7a2c31bb1cfa  Shared/ANEMemoryUtils.swift
9602d3ae751f365451e04bec13ed5e8581070a36b7ab03fe261389164785e12e  Shared/AppLogger.swift
ba253a4d05ae957e7c938016b56841aec698aa6f48dc63ef096f76eea7cabc5c  Shared/AudioMelSpectrogram.swift
ddbec84f1f8afb39759fe2513be7f3ee42f4d277feb4d9b03787f8c15d33bfee  ModelNames.swift
```

## 本地改动

- SwiftPM 只定义 `Diarizer`，不编译整库。四个未改文件保持原字节。
- `ModelNames.swift` 只保留 `ModelNames.Nemotron3`。`AppLogger.swift` 把默认子系统改成常量。
- `Nemotron3Models.swift` 使用普通 CoreML 导入，移除 Hub 下载、过期缓存清理和未列入清单的
  `.mlpackage` 回退。只从安装目录加载已编译模型和静音向量。
- 本地维护续接补丁（原补丁 SHA-256 为 `0f3d900dabe824a5fe32f147092e69a87ecdd3f1f7dd284dd89a25b2dc6911fd`，
  只取两个源文件的变更）。`Nemotron3Diarizer.swift` 用 open / closed / flushed 区分收尾是否成功，
  只有成功后才能用 `snapshotStreamingState()` 取状态。`init(config:models:resuming:)` 先调用
  `Nemotron3Types.swift` 的校验，检查四个数组、有效长度和压缩标记，再写回状态。
  调用方须保证模型修订和预设相同，重置音频前端及帧计数后另算偏移。状态只在内存中保留。
