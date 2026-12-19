//
//  Controller.m
//  Moonlight
//
//  Created by Cameron Gutman on 2/11/19.
//  Copyright © 2019 Moonlight Game Streaming Project. All rights reserved.
//

#include "VoidController.h"
#include <stdatomic.h>

static _Atomic uint64_t sNextVoidControllerInstanceId = 1;

@implementation VoidController

- (instancetype)init {
    self = [super init];
    if (self) {
        _instanceId = atomic_fetch_add_explicit(&sNextVoidControllerInstanceId, 1, memory_order_relaxed);
    }
    return self;
}

@end
