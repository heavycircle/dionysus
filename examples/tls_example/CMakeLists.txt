cmake_minimum_required(VERSION 3.20)
project(DinoExample C)

dino_executable(tls_example main.c)
target_link_libraries(tls_example PRIVATE dino_crypto)
