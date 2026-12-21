.PHONY: build run demo stop status test self-test clean

build:
	swift build -c release

run: build
	.build/release/DeskTodo

demo: build
	.build/release/DeskTodo --demo

stop: build
	.build/release/DeskTodo --stop

status: build
	.build/release/DeskTodo --status

test:
	swift test

self-test: build
	.build/release/DeskTodo --self-test

clean:
	swift package clean
	rm -rf .build
