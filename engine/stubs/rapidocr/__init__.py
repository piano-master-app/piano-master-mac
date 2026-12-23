"""占位模块。homr 用 rapidocr 读曲名，桌面端改用系统自带的文字识别，不需要它，
但 homr 在载入时就会引用这个名字。放一个空壳可以少打包约 40 MB。"""


class RapidOCR:
    def __init__(self, *args: object, **kwargs: object) -> None:
        raise RuntimeError("这个版本没有包含 rapidocr")
