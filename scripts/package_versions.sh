#!/bin/zsh
# Says whether the packages of this build are exactly those in the repository.
cd "${0:A:h}/.." || exit 2
file=Sotto.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
name="the packages are the versions in the repository"
if ! git cat-file -e "HEAD:$file" 2>/dev/null; then echo "FAIL  $name  [there are none in it]"; exit 1; fi
if ! git diff --quiet HEAD -- "$file"; then echo "FAIL  $name  [$(git diff HEAD -- "$file" | grep '"version"' | tr -s ' ' | tr '\n' ' ')]"; exit 1; fi
echo "PASS  $name"
