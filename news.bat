@echo off
perl kissreader.pl %1 %2 %3 %4 %5 %6 %7 %8 %9 -t ./theme/tight -s ./news.status -o ./news news-url.txt
if ERRORLEVEL 1 goto SHOW
goto END

:SHOW
start news\index.html
goto END

:END
