# Stage 1: Build
FROM maven:3.8-eclipse-temurin-8 AS build
WORKDIR /app
COPY app/pom.xml .
RUN mvn dependency:go-offline
COPY app/src/ src/
RUN mvn verify -DskipTests && mv target/embedash-1.1-SNAPSHOT.jar target/app.jar
RUN jar xf target/app.jar BOOT-INF/classes/static/ && mv BOOT-INF/classes/static /static

# Stage 2: NGINX Proxy with Static Extraction
FROM nginx:alpine AS ted-proxy
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /static/ /usr/share/nginx/html/static/

# Stage 3: Runtime
FROM eclipse-temurin:8-jre AS ted-app
RUN apt-get update && apt-get install -y curl && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=build /app/target/app.jar app.jar
COPY app/application-docker.properties application.properties
EXPOSE 9191
ENTRYPOINT ["java", "-jar", "app.jar", "--spring.config.location=./application.properties"]