# /// script
# requires-python = ">=3.11"
# ///
"""Builds the mock bank app Attract with the payments of a data set.

    python showcase/attract_app.py <folder with dataset.json>

Writes attract.apk into the folder. It needs the Android SDK (ANDROID_HOME) with build tools and a
platform, a JDK, and the debug keystore that Android's tools create in ~/.android.
"""
import datetime as dt
import json
import os
import pathlib
import shutil
import subprocess
import sys
import zipfile

APP = pathlib.Path(__file__).resolve().parent / "attract-app"
SDK = pathlib.Path(os.environ["ANDROID_HOME"])
LISTED_DAYS = 45


def newest(folder):
    return max((p for p in folder.iterdir() if p.is_dir()), key=lambda p: [int(n) for n in p.name.replace("android-", "").replace("-", ".").split(".") if n.isdigit()])


def run(*command):
    command = [str(c) for c in command]
    # Windows starts the SDK's .bat files only through its command interpreter.
    if command[0].endswith(".bat"):
        command = ["cmd", "/c", *command]
    subprocess.run(command, check=True)


def rows(data):
    first = dt.date.fromisoformat(data["date"]) - dt.timedelta(days=LISTED_DAYS)
    balance = data["bank"]["opening"]
    listed = []
    for row in data["bank"]["rows"]:
        balance += row["amount"]
        if row["when"][:10] >= first.isoformat():
            details = "Card payment" if row["amount"] < 0 else "Money in"
            if row["text"].startswith("TRANSFER") or row["name"] == "Rent":
                details = "Transfer"
            listed.append(dict(when=row["when"], merchant=row["name"], details=details, amount=row["amount"]))
    return dict(balance=round(balance, 2), rows=listed[::-1])


def main():
    folder = pathlib.Path(sys.argv[1]).resolve()
    data = json.loads((folder / "dataset.json").read_text(encoding="utf-8"))
    tools, platform = newest(SDK / "build-tools"), newest(SDK / "platforms") / "android.jar"
    suffix = (".exe", ".bat") if os.name == "nt" else ("", "")
    work = folder / "attract-build"
    (work / "assets").mkdir(parents=True, exist_ok=True)
    (work / "assets" / "transactions.json").write_text(json.dumps(rows(data), ensure_ascii=False), encoding="utf-8")
    run(tools / f"aapt2{suffix[0]}", "compile", "--dir", APP / "res", "-o", work / "res.zip")
    run(tools / f"aapt2{suffix[0]}", "link", "-I", platform, "--manifest", APP / "AndroidManifest.xml", "-A", work / "assets",
        "--java", work / "gen", "-o", work / "base.apk", work / "res.zip")
    sources = [*APP.rglob("*.java"), *(work / "gen").rglob("*.java")]
    run("javac", "-nowarn", "--release", "11", "-encoding", "UTF-8", "-classpath", platform, "-d", work / "classes", *sources)
    run(tools / f"d8{suffix[1]}", "--release", "--min-api", "26", "--lib", platform, "--output", work,
        *(work / "classes").rglob("*.class"))
    shutil.copy(work / "base.apk", work / "unaligned.apk")
    with zipfile.ZipFile(work / "unaligned.apk", "a") as apk:
        apk.write(work / "classes.dex", "classes.dex")
    run(tools / f"zipalign{suffix[0]}", "-f", "4", work / "unaligned.apk", work / "aligned.apk")
    keystore = pathlib.Path.home() / ".android" / "debug.keystore"
    run(tools / f"apksigner{suffix[1]}", "sign", "--ks", keystore, "--ks-pass", "pass:android", "--out", folder / "attract.apk",
        work / "aligned.apk")
    print(folder / "attract.apk")


if __name__ == "__main__":
    main()
