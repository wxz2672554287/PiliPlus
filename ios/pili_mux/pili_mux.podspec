Pod::Spec.new do |s|
  s.name         = 'pili_mux'
  s.version      = '1.0.0'
  s.summary      = 'Minimal LGPL FFmpeg stream-copy muxer (C ABI pili_mux) for PiliPlus'
  s.description  = 'Static C ABI wrapper around a minimal LGPL-only FFmpeg build, loaded from Dart FFI via DynamicLibrary.process().'
  s.homepage     = 'https://github.com/bggRGjQaUbCoE/PiliPlus'
  s.license      = { :type => 'LGPL-2.1-or-later' }
  s.author       = { 'PiliPlus' => 'example@example.com' }
  s.source       = { :path => '.' }
  s.ios.deployment_target = '14.0'
  s.static_framework = true
  s.vendored_libraries = 'libpili_mux.a'
  s.preserve_paths = 'libpili_mux.a', 'PiliMux.xcframework'

  # The archive is only referenced from Dart FFI (no Objective-C/Swift symbol
  # reference exists at link time). -force_load pulls every archive member
  # into the Runner link, and -Wl,-u,_pili_mux_* marks every C entry point as
  # a linker root so Release DEAD_CODE_STRIPPING cannot strip it (force_load
  # alone still lets dead-strip remove unreferenced C functions).
  pili_mux_lib = File.expand_path('libpili_mux.a', __dir__)
  pili_mux_roots = %w[
    pili_mux_version
    pili_mux_create
    pili_mux_start
    pili_mux_poll
    pili_mux_get_progress
    pili_mux_get_error
    pili_mux_cancel
    pili_mux_destroy
    pili_mux_set_cancel_flag
    pili_mux_probe
  ].map { |symbol| '-Wl,-u,_' + symbol }.join(' ')
  s.user_target_xcconfig = {
    'OTHER_LDFLAGS' => '$(inherited) -force_load "' + pili_mux_lib + '" ' + pili_mux_roots,
  }
end
