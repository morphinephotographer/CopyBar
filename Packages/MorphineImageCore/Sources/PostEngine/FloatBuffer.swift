import Foundation
import Darwin
final class FloatBuffer {
    private var storage: UnsafeMutableRawPointer?
    let count: Int
    init(count: Int) throws {
        self.count=count
        let address=mmap(nil,count*MemoryLayout<Float>.stride,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANON,-1,0)
        guard address != MAP_FAILED else {throw PostError.memory("Недостаточно памяти для Float32.")}
        storage=address
    }
    deinit {release()}
    func release(){if let p=storage{munmap(p,count*MemoryLayout<Float>.stride);storage=nil}}
    subscript(index:Int)->Float {storage!.assumingMemoryBound(to:Float.self)[index]}
    func withUnsafeMutableBytes<R>(_ body:(UnsafeMutableRawBufferPointer)throws->R) rethrows->R {try body(UnsafeMutableRawBufferPointer(start:storage,count:count*4))}
    func withUnsafeBufferPointer<R>(_ body:(UnsafeBufferPointer<Float>)throws->R) rethrows->R {try body(UnsafeBufferPointer(start:storage!.assumingMemoryBound(to:Float.self),count:count))}
    func withUnsafeMutableBufferPointer<R>(_ body:(UnsafeMutableBufferPointer<Float>)throws->R) rethrows->R {try body(UnsafeMutableBufferPointer(start:storage!.assumingMemoryBound(to:Float.self),count:count))}
}
