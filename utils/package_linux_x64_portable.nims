import std/[os, json]

let rootDir = getCurrentDir()

mkdir "build"
withDir "build":
  rmdir "cgsand_linux_x64_portable"
  mkdir "cgsand_linux_x64_portable"
  withDir "cgsand_linux_x64_portable":
    exec "wget https://nim-lang.org/download/nim-2.4.2-linux_x64.tar.xz"
    exec "tar xf nim-2.4.2-linux_x64.tar.xz"
    rmfile "nim-2.4.2-linux_x64.tar.xz"

    for dir in ["src", "translations", "themes", "resources", "examples"]:
      cpdir rootDir/dir, dir
    for file in ["cgsand.nimble", "config.nims", "readme.md"]:
      cpfile rootDir/file, file
    
    exec "nim-2.4.2/bin/atlas --project:. install"
    exec "nim-2.4.2/bin/atlas --project:. pin"
    exec "nim-2.4.2/bin/nim c -d:danger -o:cgsand src/cgsand.nim"
    rmdir "deps/.cache"

    writeFile "config.json", pretty %*{
      "nimCompiler": "nim-2.4.2/bin/nim",
      "nimsuggest": "nim-2.4.2/bin/nimsuggest",
    }

  rmfile "cgsand_linux_x64_portable.tar.gz"
  exec "tar -czvf cgsand_linux_x64_portable.tar.gz ./cgsand_linux_x64_portable"

