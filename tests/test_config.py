import pytest

from app.config import ConfigError, Settings, load_settings


def test_defaults():
    settings = load_settings({})
    assert settings == Settings(
        port=8080,
        log_level="INFO",
        environment=None,
        app_version="0.0.0-dev",
        fault_injection_enabled=False,
    )


def test_reads_values_from_environment():
    settings = load_settings(
        {
            "PORT": "9000",
            "LOG_LEVEL": "debug",
            "ENVIRONMENT": "staging",
            "APP_VERSION": "1.2.3",
            "FEATURE_FLAGS_URL": "http://flags.test",
        }
    )
    assert settings.port == 9000
    assert settings.log_level == "DEBUG"
    assert settings.environment == "staging"
    assert settings.app_version == "1.2.3"


@pytest.mark.parametrize("value", ["abc", "0", "65536", "-1", "80.5"])
def test_invalid_port_is_rejected(value):
    with pytest.raises(ConfigError, match="PORT"):
        load_settings({"PORT": value})


def test_invalid_log_level_is_rejected():
    with pytest.raises(ConfigError, match="LOG_LEVEL"):
        load_settings({"LOG_LEVEL": "LOUD"})


def test_empty_values_fall_back_to_defaults():
    settings = load_settings({"PORT": "", "LOG_LEVEL": "", "ENVIRONMENT": "", "APP_VERSION": ""})
    assert settings == load_settings({})


@pytest.mark.parametrize(
    ("value", "expected"),
    [("true", True), ("TRUE", False), ("True", False), ("1", False), ("yes", False), ("", False)],
)
def test_fault_flag_requires_exact_true(value, expected):
    assert load_settings({"FAULT_INJECTION_ENABLED": value}).fault_injection_enabled is expected


def test_staging_requires_feature_flags_url():
    with pytest.raises(ConfigError, match="FEATURE_FLAGS_URL"):
        load_settings({"ENVIRONMENT": "staging"})
