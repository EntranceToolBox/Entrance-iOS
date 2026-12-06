#import "NodeRunner.h"
#import <NodeMobile/NodeMobile.h>
#include <cstring>
#include <vector>

void EntranceLaunchNode(NSArray<NSString *> *arguments) {
    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        std::size_t size = 0;
        for (NSString *argument in arguments) {
            size += std::strlen(argument.UTF8String) + 1;
        }

        // libuv expects every argument to be in a single writable buffer.
        std::vector<char> buffer(size);
        std::vector<char *> argv;
        argv.reserve(arguments.count + 1);
        char *cursor = buffer.data();
        for (NSString *argument in arguments) {
            const char *value = argument.UTF8String;
            const std::size_t length = std::strlen(value) + 1;
            std::memcpy(cursor, value, length);
            argv.push_back(cursor);
            cursor += length;
        }
        argv.push_back(nullptr);
        node_start(static_cast<int>(arguments.count), argv.data());
    }];
    thread.name = @"Entrance Node";
    thread.stackSize = 2 * 1024 * 1024;
    [thread start];
}
