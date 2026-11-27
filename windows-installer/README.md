# Windows 安装器

Windows 上可使用 Inno Setup 6.3 或更新版本对现有 x64 Release 目录打包。

```powershell
fvm dart script/build/build_windows.dart --prepare-only
fvm dart script/build/build_windows.dart --package-only --inno
```

如果 ISCC 不在 PATH，可把它的完整路径写到 `ISCC`，或把安装目录写到
`INNO_SETUP_HOME`。产物写到 `build/windows/installer/windows-installer.exe`。
第一步构建 Flutter Release，第二步可直接读取签名流程回灌后的同一目录。
现有 CI 继续用不带 `--inno` 的兼容入口。

本机升级验证应覆盖未安装、旧安装器写入的默认和自选目录、运行中的旧版、
取消后重试、隐藏或最大化窗口恢复，以及升级后从开始菜单和卸载列表启动操作。
检查旧卸载脚本在原地升级成功后退役，并在卸载后核对安装目录里的自有文件及
Breeze 的用户数据。新旧安装目录互不重叠时，旧安装仍可单独卸载。
