# Patched for macOS 13 (Ventura) / Apple Clang 15 compatibility.
#
# homebrew-core's pydantic (since 2.14.2) lists `python@3.14` next to
# `python@3.15` as a build/test dependency so its bottles ship the library for
# both interpreters. No Ventura bottle exists for python@3.14, so core's
# formula would pull in a from-source CPython 3.14 build (a long PGO build)
# that nothing here uses: this tap's python@3.14 override was retired on
# 2026-10-25 when every venv, pipx install and Homebrew dependent moved to
# python@3.15. When this override was written that build also failed (core
# passed `--with-tail-call-interp` unconditionally); core now gates the flag,
# and whether core's python@3.14 builds here today is untested.
#
# Fix: drop the `python@3.14` dependency and build only against this tap's
# python@3.15. The install and test blocks are unchanged:
# `python3_interpreters` derives the interpreter list from `deps`, so removing
# the dependency removes the loop iteration. Otherwise identical to
# homebrew-core (bottle block omitted; no bottle applies here).
#
# Bumped to 2.14.4 (2026-12-05) in lockstep with core.
#
# Keep in version lockstep with homebrew-core: re-copy the core formula
# (`brew cat homebrew/core/pydantic`) on every bump and re-remove the
# `python@3.14` line.
#
# Remove this formula once homebrew-core drops `python@3.14` from pydantic, or
# once a python@3.14 keg is wanted here again.
class Pydantic < Formula
  include Language::Python::Virtualenv

  desc "Data validation using Python type hints"
  homepage "https://pydantic.dev/docs/validation"
  url "https://files.pythonhosted.org/packages/8e/25/3ec212432a6031b65f043eaca9c820ddf87c0d0aa330023e64f79fcb5db6/pydantic-2.14.4.tar.gz"
  sha256 "7c19f1d46f8accf55a4617a6116e1ade64840870f397b846a2c53fb9019414ba"
  license "MIT"
  version_scheme 1
  compatibility_version 1

  depends_on "maturin" => :build
  depends_on "python@3.15" => [:build, :test]
  depends_on "rust" => :build

  resource "annotated-types" do
    url "https://files.pythonhosted.org/packages/5f/56/a8120250d128bed162cd73c76d45f6ef9991f3e068f62a8ee060afa3104a/annotated_types-0.8.0.tar.gz"
    sha256 "13b2beaad985e05e2d6407ee4c4f35590b11f8d693a258a561055cac8f64cab7"
  end

  resource "pydantic-core" do
    url "https://files.pythonhosted.org/packages/fb/63/0ceb815a7762576027ce388544c573d440574f95afb1302a2496b96db548/pydantic_core-2.50.5.tar.gz"
    sha256 "1e740886083ff95530d694e6a3f09ed914bcf92a496d16acd307c6c3484fc36d"
  end

  resource "typing-extensions" do
    url "https://files.pythonhosted.org/packages/f6/cc/6253133b5bb138fc3306cebfbda2c520f545d36b5be2c7255cc528bb45d6/typing_extensions-4.16.0.tar.gz"
    sha256 "dc983d19a509c94dba722ee6abd33940f7c05a89e243c47e907eb4db6f1a43e5"
  end

  resource "typing-inspection" do
    url "https://files.pythonhosted.org/packages/ff/50/0195198eb1d75bab716bb0a813abea4cc394bfa17a92a189f021a34859af/typing_inspection-0.4.5.tar.gz"
    sha256 "7f16c411e7930dc79596d42ab44672a3fe5f60eb34b781a1647e7872363120c7"
  end

  allow_network_access! :build

  def install
    python3_interpreters.each do |python3|
      resources.each do |r|
        r.stage do
          build_isolation = r.name != "pydantic-core"
          system python3, "-m", "pip", "install", *std_pip_args(build_isolation:), "."
        end
      end

      system python3, "-m", "pip", "install", *std_pip_args(build_isolation: true), "."
    end
  end

  test do
    python3_interpreters.each do |python3|
      system python3, "-c", <<~PYTHON
        from pydantic import BaseModel, ValidationError

        class Model(BaseModel):
            value: int

        assert Model(value="42").model_dump() == {"value": 42}
        try:
            Model(value="invalid")
        except ValidationError as error:
            assert error.errors()[0]["type"] == "int_parsing"
        else:
            raise AssertionError("Invalid input was accepted")
      PYTHON
    end
  end
end
