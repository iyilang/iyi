# Dependencies of the program: liba is outbid by libb's minimum, libc is a directory beside the project.
module example.test/user/app

require example.test/user/liba v1.0.0 as a
require example.test/user/libb v1.0.0

replace example.test/user/libc => ../libc
require example.test/user/libc v1.0.0
