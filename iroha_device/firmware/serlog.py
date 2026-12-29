# XIAO のログを記録する。抜き差し・再起動のあとも開き直す。1200bps では開かない（書き込みの状態に入るため）
import os, sys, termios, time, select, glob, fcntl, struct
dur = float(sys.argv[1]); fds = {}; t = time.time()
def opened(p):
    fd = os.open(p, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    a = termios.tcgetattr(fd); a[0] = a[1] = a[3] = 0; a[2] = termios.CS8 | termios.CREAD | termios.CLOCAL; a[4] = a[5] = termios.B115200
    termios.tcsetattr(fd, termios.TCSANOW, a); fcntl.ioctl(fd, termios.TIOCMBIS, struct.pack('I', termios.TIOCM_DTR)); return fd
while time.time() - t < dur:
    for p in glob.glob('/dev/cu.usbmodem*'):
        if p not in fds.values():
            try: fds[opened(p)] = p
            except OSError: pass
    if not fds: time.sleep(0.2); continue
    for fd in select.select(list(fds), [], [], 0.5)[0]:
        try: d = os.read(fd, 4096)
        except BlockingIOError: continue
        except OSError: d = b''
        if d: sys.stdout.write(d.decode('utf-8', 'replace').replace('\r', '')); sys.stdout.flush()
        else: os.close(fd); del fds[fd]
