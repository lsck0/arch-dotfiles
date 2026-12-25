import os


def __main__(args):
    assert os.environ["QT_QPA_PLATFORM"] == "offscreen", "krita: warming the db would open a window"
    assert not os.environ["XDG_DATA_HOME"].startswith(os.path.expanduser("~/.local")), "krita: warming the live db"
