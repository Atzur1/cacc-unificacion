# Puerta de entrada del Portal Deportivo (gateway). Se construye con docker compose desde esta carpeta (ver docker-compose.yml):
#   context:          ../gateway/CaccGateway
#   additional_contexts.deportivo_front: el FrontEnd del Deportivo (carpeta FrontEnd de SU repositorio, en el tag acordado)
#
# El frontend de ellos se compila desde su codigo fuente, sin modificarlo, y el gateway lo sirve. No se usa su imagen de nginx.

# ---- 1) Frontend del Deportivo, tal cual ----
FROM node:22-alpine AS frontend
WORKDIR /app
COPY --from=deportivo_front package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY --from=deportivo_front . .
RUN npx ng build --configuration production
# Angular deja los archivos en dist/<proyecto>/browser. Se copian a una carpeta fija para no depender del nombre del proyecto.
RUN mkdir -p /out && cp -r "$(dirname "$(find dist -name index.html | head -n 1)")"/. /out/

# ---- 2) Gateway ----
FROM mcr.microsoft.com/dotnet/sdk:9.0 AS build
WORKDIR /src
COPY CaccGateway.csproj ./
RUN dotnet restore
COPY . .
RUN dotnet publish -c Release -o /app/publish --no-restore /p:UseAppHost=false

FROM mcr.microsoft.com/dotnet/aspnet:9.0 AS runtime
WORKDIR /app
COPY --from=build /app/publish ./
COPY --from=frontend /out /app/frontend-deportivo
ENV ASPNETCORE_HTTP_PORTS=8080 \
    Gateway__CarpetaFrontendDeportivo=/app/frontend-deportivo
USER $APP_UID
EXPOSE 8080
ENTRYPOINT ["dotnet", "CaccGateway.dll"]
