# Stage 1: Build
FROM maven:3.8-eclipse-temurin-8 AS build
WORKDIR /app
COPY app/pom.xml .
RUN mvn dependency:go-offline
COPY app/src/ src/
RUN mvn verify -DskipTests && mv target/embedash-1.1-SNAPSHOT.jar target/app.jar

# Stage 2: Runtime
FROM eclipse-temurin:8-jre
RUN apt-get update && apt-get install -y curl && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=build /app/target/app.jar app.jar
COPY app/application.properties application.properties
EXPOSE 9191
ENTRYPOINT ["java", "-jar", "app.jar", "--spring.config.location=./application.properties"]