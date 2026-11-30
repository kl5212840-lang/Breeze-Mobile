# Breeze Flatpak

当前清单使用 `io.github.windy.breeze` 和 GNOME 50。可在任意支持 Dart 的开发机核对清单，再在 Linux 上生成本地包。

```sh
fvm dart script/build/build_linux_flatpak.dart --check-manifest
fvm dart script/build/build_linux_flatpak.dart --local-only
```

已有 `build/linux/x64/release/bundle` 时可用 `--package-only` 直接打包。
`--local-only` 跳过 Sentry 符号上传。生成的 `breeze.flatpak` 来自本机的导出仓库。
如提供 `MANIFEST`，构建和导出都使用该清单。迁移来源时保留应用 ID 和
运行时声明，先在 Linux 用户配置中核对覆盖现有安装后的数据、桌面入口和更新来源。
