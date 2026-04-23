#!/bin/bash
JAR_PATH="app/target/embedash-1.1-SNAPSHOT.jar"
 
if [ ! -f "$JAR_PATH" ]; then
  echo "FAIL: JAR not found at $JAR_PATH"
  exit 1
fi
 
if ! jar tf "$JAR_PATH" > /dev/null 2>&1; then
  echo "FAIL: JAR is corrupted or invalid"
  exit 1
fi
 
echo "PASS: JAR is valid"