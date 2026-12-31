# frozen_string_literal: true

require_relative 'spec_helper'

# checkfavors is a wrapper while it is phased out: it runs favor check, and
# tells favor it was started as checkfavors so favor can say how to move.
RSpec.describe 'checkfavors.lic' do
  let(:path) { File.expand_path('../checkfavors.lic', __dir__) }

  it 'runs favor check as checkfavors and waits for it' do
    allow(DRC).to receive(:wait_for_script_to_complete)

    eval(File.read(path), TOPLEVEL_BINDING.dup, path, 1)

    expect(DRC).to have_received(:wait_for_script_to_complete).with('favor', %w[check checkfavors])
  end
end
