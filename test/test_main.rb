# frozen_string_literal: true

# Unit tests for main.rb.
# Run with: ruby test/test_main.rb

require 'coverage'
Coverage.start(lines: true)

require 'rspec/autorun'
require 'open3'
require 'stringio'
require 'tmpdir'
require 'rbconfig'

MAIN_RB = File.expand_path('../main.rb', __dir__)
require MAIN_RB

# Prints one line per example, grouped by describe/context, plus a summary.
class ReadableFormatter
  RSpec::Core::Formatters.register self, :example_group_started, :example_group_finished,
                                   :example_passed, :example_failed, :example_pending,
                                   :dump_failures, :dump_summary

  def initialize(output)
    @output = output
    @depth = 0
  end

  def example_group_started(notification)
    @output.puts if @depth.zero?
    @output.puts "#{indent}#{notification.group.description}"
    @depth += 1
  end

  def example_group_finished(_notification)
    @depth -= 1
  end

  def example_passed(notification)
    @output.puts "#{indent}[PASS] #{notification.example.description}"
  end

  def example_failed(notification)
    @output.puts "#{indent}[FAIL] #{notification.example.description}"
  end

  def example_pending(notification)
    @output.puts "#{indent}[SKIP] #{notification.example.description}"
  end

  def dump_failures(notification)
    return if notification.failed_examples.empty?

    @output.puts "\nFailures:"
    notification.failed_examples.each_with_index do |example, index|
      @output.puts "\n  #{index + 1}) #{example.full_description}"
      @output.puts "     #{example.exception.class}: #{example.exception.message}".gsub("\n", "\n     ")
      location = example.exception.backtrace&.find { |l| l.include?(__dir__) || l.include?(MAIN_RB) }
      @output.puts "     # #{location}" if location
    end
  end

  def dump_summary(summary)
    @output.puts "\n#{summary.example_count} examples, #{summary.failure_count} failures, " \
                 "#{summary.pending_count} pending (#{summary.formatted_duration})"
  end

  private

  def indent
    '  ' * @depth
  end
end

RSpec.configure do |config|
  config.formatter = ReadableFormatter
  config.color = false
end

RSpec.describe 'main.rb' do
  around do |example|
    saved_env = ENV.to_h
    example.run
  ensure
    ENV.replace(saved_env)
  end

  describe '#get_env_variable' do
    it 'returns the value when the variable is set' do
      ENV['AC_TEST_KEY'] = 'value'
      expect(get_env_variable('AC_TEST_KEY')).to eq('value')
    end

    it 'returns nil when the variable is missing' do
      ENV.delete('AC_TEST_KEY')
      expect(get_env_variable('AC_TEST_KEY')).to be_nil
    end

    it 'returns nil when the variable is empty' do
      ENV['AC_TEST_KEY'] = ''
      expect(get_env_variable('AC_TEST_KEY')).to be_nil
    end
  end

  describe '#capitalize_first_char' do
    it 'capitalizes only the first character' do
      expect(capitalize_first_char(+'debugStaging')).to eq('DebugStaging')
    end

    it 'leaves an already capitalized string unchanged' do
      expect(capitalize_first_char(+'Release')).to eq('Release')
    end

    it 'handles a single character' do
      expect(capitalize_first_char(+'a')).to eq('A')
    end

    it 'raises ArgumentError with context for an empty string' do
      expect { capitalize_first_char(+'') }
        .to raise_error(ArgumentError, /capitalize_first_char: expected a non-empty string, got ""/)
    end

    it 'raises ArgumentError with context for nil' do
      expect { capitalize_first_char(nil) }
        .to raise_error(ArgumentError, /capitalize_first_char: expected a non-empty string, got nil/)
    end
  end

  describe '#run_command' do
    let(:gradle_command) do
      'cd /project && chmod +x ./gradlew && ./gradlew clean app:assembleDebug app:assembleAndroidTest'
    end

    # Replaces Kernel#system so no real command is executed.
    # Returns an array that collects every command passed to system.
    def stub_system(result)
      commands = []
      allow(self).to receive(:system) do |command|
        commands << command
        result
      end
      commands
    end

    it 'passes the composed command to system and prints it' do
      commands = stub_system(true)
      expect { run_command(gradle_command) }.to output("@@[command] #{gradle_command}\n").to_stdout
      expect(commands).to eq([gradle_command])
    end

    it 'does not exit when the command succeeds' do
      stub_system(true)
      expect { expect { run_command(gradle_command) }.not_to raise_error }.to output.to_stdout
    end

    it 'exits with the command exit status when the command fails' do
      # Sets $? to a non-zero status by running a trivial Ruby process, not the toolchain.
      allow(self).to receive(:system) do |_command|
        Process.wait(Process.spawn(RbConfig.ruby, '-e', 'exit 3'))
        false
      end
      expect do
        expect { run_command(gradle_command) }
          .to raise_error(SystemExit) { |e| expect(e.status).to eq(3) }
      end.to output("@@[command] #{gradle_command}\n").to_stdout
    end

    it 'passes an empty command through unchanged' do
      commands = stub_system(true)
      expect { run_command('') }.to output("@@[command] \n").to_stdout
      expect(commands).to eq([''])
    end
  end

  describe 'required environment variables' do
    let(:tmpdir) { Dir.mktmpdir }
    after { FileUtils.rm_rf(tmpdir) }

    # All other required variables are valid; the variable under test is overridden.
    # AC_ENV_FILE_PATH is validated before the gradle command, so a missing
    # value aborts before any build step runs.
    let(:base_env) do
      {
        'AC_MODULE' => 'app',
        'AC_REPOSITORY_DIR' => tmpdir,
        'AC_OUTPUT_DIR' => File.join(tmpdir, 'output'),
        'AC_PROJECT_PATH' => nil,
        'AC_ENV_FILE_PATH' => File.join(tmpdir, 'env')
      }
    end

    def run_main(env)
      Open3.capture3(env, "#{RbConfig.ruby} #{MAIN_RB}")
    end

    {
      'AC_ENV_FILE_PATH' => 'Missing AC_ENV_FILE_PATH variable.'
    }.each do |key, message|
      it "aborts when #{key} is missing" do
        stdout, stderr, status = run_main(base_env.merge(key => nil))
        expect(status.success?).to be(false)
        expect(stderr).to include(message)
        expect(stdout).not_to include('@@[command]')
      end

      it "aborts when #{key} is empty" do
        stdout, stderr, status = run_main(base_env.merge(key => ''))
        expect(status.success?).to be(false)
        expect(stderr).to include(message)
        expect(stdout).not_to include('@@[command]')
      end
    end
  end
end

# Print the coverage report after all examples have run.
RSpec.configure do |config|
  config.after(:suite) do
    lines = Coverage.result.fetch(MAIN_RB, {})[:lines] || []
    relevant = lines.compact
    covered = relevant.count(&:positive?)
    percent = relevant.empty? ? 0.0 : (covered * 100.0 / relevant.size)
    puts "\nCoverage report"
    puts format('  main.rb: %<covered>d / %<total>d lines (%<percent>.1f%%)',
                covered: covered, total: relevant.size, percent: percent)
    puts '  (top-level script body is exercised via subprocess and is not counted here)'
  end
end
