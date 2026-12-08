"""Run production Java segment-stream regressions without Android or a device."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
JAVA_BIN = Path(os.environ.get('JAVA_HOME', '')) / 'bin'
JAVAC = str(JAVA_BIN / 'javac.exe') if (JAVA_BIN / 'javac.exe').is_file() else shutil.which('javac')
JAVA = str(JAVA_BIN / 'java.exe') if (JAVA_BIN / 'java.exe').is_file() else shutil.which('java')


@unittest.skipUnless(JAVAC and JAVA, 'Requires a JDK with javac and java')
class TsSegmentInputStreamTest(unittest.TestCase):
    def test_production_stream(self):
        with tempfile.TemporaryDirectory(prefix='kazumi-ts-stream-') as directory:
            subprocess.run([JAVAC, '-encoding', 'UTF-8', '-d', directory,
                str(ROOT / 'android/app/src/main/kotlin/com/example/kazumi/TsSegmentInputStream.java'),
                str(ROOT / 'test/TsSegmentInputStreamTest.java')], check=True, cwd=ROOT)
            subprocess.run([JAVA, '-cp', directory,
                'com.example.kazumi.TsSegmentInputStreamTest'], check=True, cwd=ROOT)


if __name__ == '__main__':
    unittest.main(verbosity=2)
