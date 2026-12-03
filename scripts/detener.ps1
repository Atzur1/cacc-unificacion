# Frena todo lo que levanta iniciar.ps1: las dos APIs, el gateway y el servidor de desarrollo del login unico.
Get-CimInstance Win32_Process |
    Where-Object {
        ($_.CommandLine -match 'ApiGestion\.(csproj|dll|exe)|CACC\.API\.(csproj|dll|exe)|CaccGateway\.(csproj|dll|exe)') -or
        ($_.CommandLine -match 'ng(\.cmd)? serve|@angular[\\/]cli')
    } |
    Where-Object { $_.Name -match '^(dotnet|ApiGestion|CACC\.API|CaccGateway|node|cmd)(\.exe)?$' -and $_.ProcessId -ne $PID } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep 2
Write-Host 'Todo detenido.'
