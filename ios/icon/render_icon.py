"""从 icon.svg 导出 1024×1024 的 iOS 图标，圆角由系统添加。

安装依赖：python -m pip install Pillow resvg-py==0.6.0
用法：python render_icon.py [输出.png]，默认更新 Xcode 的 AppIcon。
"""
from io import BytesIO
from pathlib import Path
import sys

from PIL import Image
from resvg_py import svg_to_bytes

SOURCE = Path(__file__).with_name("icon.svg")
OUT_DEFAULT = (SOURCE.parents[1] / "App/App/Assets.xcassets"
               / "AppIcon.appiconset/AppIcon-512@2x.png")


def main(out_path):
    # 先放大渲染，再抗锯齿缩小。保留完整方形背景，去掉 PNG 的 alpha 通道。
    png = svg_to_bytes(svg_path=str(SOURCE), zoom=3, skip_system_fonts=True)
    with Image.open(BytesIO(png)) as image:
        if image.getchannel("A").getextrema() != (255, 255):
            raise ValueError("AppIcon 的背景必须完全不透明")
        icon = image.convert("RGB").resize((1024, 1024), Image.Resampling.LANCZOS)
        icon.save(out_path, "PNG", optimize=True)
    print("saved", out_path)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else OUT_DEFAULT)
