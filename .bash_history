echo PROBE_BEGIN; (exec 3<>/dev/tcp/192.168.17.226/2222; timeout 3 head -c 200 <&3) | tr -d '\0' | head -1; echo; echo PROBE_END
echo HB_BEGIN; (exec 3<>/dev/tcp/192.168.17.226/2222; printf 'SSH-2.0-probe\r\n' >&3; timeout 3 head -c 4000 <&3 | od -An -c | head -60); echo HB_END
echo PROBE_BEGIN; (exec 3<>/dev/tcp/192.168.17.226/2222; timeout 3 head -c 200 <&3) | tr -d '\0' | head -1; echo; echo PROBE_END
echo HB_BEGIN; (exec 3<>/dev/tcp/192.168.17.226/2222; printf 'SSH-2.0-probe\r\n' >&3; timeout 4 cat <&3 | tr -c '[:print:]' '\n' | grep -E 'ssh-|rsa|curve|aes|hmac|nistp|ed25519|none|diffie|dss'); echo HB_END
ls
cd ..
ls
ls -lh
htopq
ls
htop
ls
vi i.txt
htop
cls
clear
htop
cd tb
ls
cat enable_fb.sh 
vi h.txt
ls
ls -l
mkdir test
ls
./tabby myssh_com.tabbyprojects.myssh_1.0.t 
mkdir tb
cd tb
chmod +x vm
./vm -i
./vm myssh_com.tabbyprojects.myssh_1.0.t root@192.168.17.226 
./vm myssh_com.tabbyprojects.myssh_1.0.t root@192.168.17.226 2222
./vm myssh_com.tabbyprojects.myssh_1.0.t root@192.168.17.226:2222
./vm myssh_com.tabbyprojects.myssh_1.0.t 
./vm myssh_com.tabbyprojects.myssh_1.0.t root@192.168.17.226 -p 2222
htop
cdls
ls
ps -ef |grep vm
kill -2 2022
kill -2 2202
ps -ef |grep vm
kill 29  2202
kill -9  2202
ps -ef |grep vm
chmod +x tabby 
./tabby myssh_com.tabbyprojects.myssh_1.0.t 
ls
./tabby myssh_com.tabbyprojects.myssh_1.0.t 
ls
clear
