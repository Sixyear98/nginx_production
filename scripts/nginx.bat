@echo off
setlocal DisableDelayedExpansion

if not "%~3"=="" goto :usage_error
set "action=%~1"
set "service=%~2"
if not defined action goto :show_help
if "%action%"=="help" goto :show_help
if "%action%"=="-h" goto :show_help
if "%action%"=="--help" goto :show_help

for %%A in (check up recreate reload restart status logs install-secret migrate) do if "%action%"=="%%A" goto :check_arguments
goto :usage_error

:check_arguments
if not defined service goto :check_arity
for %%S in (nginx_01 nginx_02 nginx_ui) do if "%service%"=="%%S" goto :check_arity
goto :usage_error

:check_arity
if "%action%"=="recreate" if not defined service goto :usage_error
if "%action%"=="reload" if not defined service goto :usage_error
if "%action%"=="restart" if not defined service goto :usage_error
if "%action%"=="install-secret" if defined service goto :usage_error
if "%action%"=="migrate" if defined service goto :usage_error

pushd "%~dp0.." || exit /b 1
call :%action%
set "result=%errorlevel%"
popd
exit /b %result%

:check
call :compose config -q
if errorlevel 1 exit /b %errorlevel%
if defined service goto :check_selected
call :test_service nginx_01
if errorlevel 1 exit /b %errorlevel%
call :test_service nginx_02
if errorlevel 1 exit /b %errorlevel%
call :test_service nginx_ui
exit /b %errorlevel%

:check_selected
call :test_service %service%
exit /b %errorlevel%

:test_service
call :compose run --rm --no-deps -T --entrypoint nginx %1 -t
exit /b %errorlevel%

:up
call :check
if errorlevel 1 exit /b %errorlevel%
call :compose up -d --wait %service%
if errorlevel 1 exit /b %errorlevel%
call :status
exit /b %errorlevel%

:recreate
call :check
if errorlevel 1 exit /b %errorlevel%
call :compose up -d --wait --force-recreate %service%
if errorlevel 1 exit /b %errorlevel%
call :status
exit /b %errorlevel%

:reload
call :compose exec -T %service% nginx -t
if errorlevel 1 exit /b %errorlevel%
call :compose exec -T %service% nginx -s reload
exit /b %errorlevel%

:restart
call :compose restart %service%
exit /b %errorlevel%

:status
call :compose ps -a %service%
exit /b %errorlevel%

:logs
call :compose logs --tail=100 %service%
exit /b %errorlevel%

:install-secret
call :compose exec -T nginx_ui cat /etc/nginx-ui/.install_secret
exit /b %errorlevel%

:migrate
call :check
if errorlevel 1 exit /b %errorlevel%
call :compose up -d --wait --remove-orphans
if errorlevel 1 exit /b %errorlevel%
call :status
exit /b %errorlevel%

:compose
if defined NGINX_ENV_FILE (
    docker compose --env-file "%NGINX_ENV_FILE%" %*
) else (
    docker compose %*
)
exit /b %errorlevel%

:usage_error
call :show_help 1>&2
exit /b 2

:show_help
echo Usage: nginx.bat ^<command^> [service]
echo Services: nginx_01, nginx_02, nginx_ui
echo.
echo   check [service]      Validate Compose and run nginx -t in temporary containers.
echo   up [service]         Validate, start, wait for health and show container status.
echo   recreate ^<service^>   Validate and recreate one service with the current .env.
echo   reload ^<service^>     Validate and reload Nginx in a running container.
echo   restart ^<service^>    Restart one service using its existing container settings.
echo   status [service]     Show containers, including stopped containers.
echo   logs [service]       Show the last 100 log lines per service.
echo   install-secret       Print the Nginx UI first-run installation secret.
echo   migrate              Start all services and remove old Compose orphans.
echo   help                 Show this help.
echo.
echo NGINX_ENV_FILE may select another env file. Relative paths use the project root.
exit /b 0
