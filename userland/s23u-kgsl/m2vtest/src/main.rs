//! m2vtest: metal2vulkan's runtime (the Metal API on Vulkan) inside an iOS process, on Turnip's KGSL backend: the same
//! translator gpu-host runs today, here with no hop. Instance, device, a shared buffer, a blit fill, commit, wait, check.
use metal2vulkan_runtime::{Device, DeviceOptions, Instance, MemoryClass};

fn main() {
    let t0 = std::time::Instant::now();
    let instance = Instance::new(&[]).expect("instance");
    let physical = instance.physical_devices().expect("physical devices");
    println!("m2vtest: {} physical device(s)", physical.len());
    let p = &physical[0];
    match p.check() {
        Ok(_) => println!("m2vtest: the device meets metal2vulkan's floor"),
        Err(e) => { println!("m2vtest: below the floor: {e:?}"); std::process::exit(2) }
    }
    let mut options = DeviceOptions::default();
    options.pipeline_cache_dir = Some("/private/var/tmp/m2vcache".into());
    let device = Device::new(p, options).expect("device");
    println!("m2vtest: device up in {:?}, unified memory {}", t0.elapsed(), device.has_unified_memory());
    const LEN: u64 = 4 << 20;
    let block = device.take_block(MemoryClass::Shared, LEN).expect("block");
    let buffer = device.new_buffer(block.id, 0, LEN, None).expect("buffer");
    let queue = device.new_command_queue(16).expect("queue");
    let mut ok_runs = 0;
    let mut best = std::time::Duration::MAX;
    for run in 0..20u8 {
        let value = 0x40 + run;
        let cb = queue.command_buffer().expect("command buffer");
        let mut blit = cb.blit_command_encoder().expect("blit encoder");
        blit.fill_buffer(&buffer, 0..LEN, value).expect("fill");
        blit.end_encoding();
        let t = std::time::Instant::now();
        cb.commit().expect("commit");
        cb.wait_until_completed().expect("wait");
        best = best.min(t.elapsed());
        let bytes = unsafe { std::slice::from_raw_parts(buffer.contents().expect("contents").as_ptr(), LEN as usize) };
        if bytes.iter().all(|&b| b == value) { ok_runs += 1 }
    }
    println!("m2vtest: 20 Metal command buffers (blit fill 4 MiB): {ok_runs}/20 correct, best commit->completed {best:?} -> {}",
             if ok_runs == 20 { "PASS" } else { "FAIL" });
    std::process::exit(if ok_runs == 20 { 0 } else { 3 });
}
